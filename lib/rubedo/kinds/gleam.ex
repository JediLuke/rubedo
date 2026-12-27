defmodule Rubedo.Kinds.Gleam do
  @moduledoc """
  A box whose inside is Gleam.

      {"source": "pub fn handle(port: String, n: Int, state: Nil) {\\n  Ok(#([#(\\"out\\", n * 2)], state))\\n}"}

  `source` is a Gleam module. Its `handle` answers `Ok(#(emits, state))`,
  where `emits` is a list of `#(port, payload)`, or `Error(#(reason,
  state))`; it may have a `pub fn init(config)` that gives the state to
  begin with. The tool turns those into the answers every kind gives.

  Gleam checks its types when the source is compiled and forgets them
  afterwards: what arrives on a port is whatever was sent, whatever the
  source says it is. Give the port a type in `types` to have it checked at
  the door.

  The source is compiled by the `gleam` program, which must be installed:
  on the PATH, or named by `config :rubedo, gleam: "/path/to/gleam"`. Only
  the language itself is to hand, not its standard library.

  This is not a sandbox.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def language, do: "gleam"

  alias Rubedo.Kinds.Body

  @impl true
  defdelegate ports(config), to: Body

  @impl true
  def check(%{"source" => source} = config) when is_binary(source) do
    with true <- Body.port_names_ok(config),
         {:ok, _forms} <- forms(source) do
      :ok
    end
  end

  def check(_),
    do: {:error, ~s|gleam needs {"source": "pub fn handle(port, payload, state) { ... }"}|}

  @doc "Where the Gleam compiler is, or `nil` if it is not installed."
  def compiler, do: System.find_executable(Application.get_env(:rubedo, :gleam, "gleam"))

  @impl true
  def init(config, %{path: path}) do
    module = Body.module_name(path, "Gleam")
    load(module, Map.fetch!(config, "source"))
    {:ok, [], %{module: module, user: Body.start(module, config)}}
  end

  @impl true
  def effect(_config), do: :io

  @impl true
  def migrate(_old, new, %{module: module} = state) do
    load(module, Map.fetch!(new, "source"))
    {:ok, state}
  end

  @impl true
  def handle(port, payload, %{module: module, user: user} = state) do
    case module.handle(port, payload, user) do
      {:ok, {emits, user}} ->
        {:ok, for({port, payload} <- emits, do: {:emit, port, payload}), %{state | user: user}}

      {:error, {reason, user}} ->
        {:fail, reason, %{state | user: user}}
    end
  end

  defp load(module, source) do
    {:ok, forms} = forms(source)

    forms =
      Enum.map(forms, fn
        {:attribute, at, :module, _} -> {:attribute, at, :module, module}
        form -> form
      end)

    {:ok, ^module, binary, _warnings} = :compile.forms(forms, [:binary, :return])
    Body.load(module, binary, "box.gleam")
  end

  # Gleam source -> the Erlang the Gleam compiler writes -> Erlang forms.
  # The compiler is another program and takes a moment, and the same source
  # is asked about at every edit of the graph, so the answer is kept.
  defp forms(source) do
    key = {__MODULE__, :crypto.hash(:sha256, source)}

    case :persistent_term.get(key, nil) do
      nil ->
        answer = translate(source)
        # an answer that says the compiler is missing is not one to keep
        if compiler(), do: :persistent_term.put(key, answer)
        answer

      answer ->
        answer
    end
  end

  defp translate(source) do
    case compiler() do
      nil ->
        {:error, "Gleam is not installed: there is no gleam program on the PATH"}

      gleam ->
        dir = Path.join(System.tmp_dir!(), "rubedo-gleam-#{System.unique_integer([:positive])}")
        File.mkdir_p!(Path.join(dir, "src"))
        File.mkdir_p!(Path.join(dir, "lib"))
        File.write!(Path.join(dir, "gleam.toml"), ~s(name = "rubedo_box"\nversion = "0.0.0"\n))
        File.write!(Path.join(dir, "src/rubedo_box.gleam"), source)
        out = Path.join(dir, "out")

        args =
          ~w(compile-package --target erlang --no-beam --package #{dir} --out #{out} --lib #{Path.join(dir, "lib")})

        {output, status} = System.cmd(gleam, args, stderr_to_stdout: true, env: [{"NO_COLOR", "1"}])

        answer =
          if status == 0 do
            erl = Path.join(out, "_gleam_artefacts/rubedo_box.erl")
            {:ok, forms} = :epp.parse_file(String.to_charlist(erl), [])
            forms = Enum.reject(forms, &match?({:attribute, _, :file, _}, &1))

            if Enum.any?(forms, &match?({:function, _, :handle, 3, _}, &1)),
              do: {:ok, forms},
              else: {:error, "the source has no pub fn handle(port, payload, state)"}
          else
            {:error, tidy(output)}
          end

        File.rm_rf!(dir)
        answer
    end
  end

  # the compiler's report, on one line
  defp tidy(output) do
    output
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
    |> String.slice(0, 400)
  end
end
