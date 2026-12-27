defmodule Rubedo.Kinds.Lfe do
  @moduledoc """
  A box whose inside is Lisp Flavoured Erlang.

      {"source": "(defun handle ((#\\"in\\" n state) (tuple 'ok (list (tuple 'emit #\\"out\\" (* n 2))) state)))"}

  `source` is the functions of a module, without the `defmodule`: the tool
  names the module. It defines `handle/3` and may define `init/1`. A port
  name is a binary, which LFE writes `#"in"`. See `Rubedo.Kinds.Body` for
  the contract.

  This is not a sandbox.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def language, do: "lfe"

  alias Rubedo.Kinds.Body

  @impl true
  defdelegate ports(config), to: Body

  @impl true
  def check(%{"source" => source} = config) when is_binary(source) do
    with true <- Body.port_names_ok(config),
         {:ok, _binary} <- compile(:rubedo_check, source) do
      :ok
    end
  end

  def check(_), do: {:error, ~s|lfe needs {"source": "(defun handle ((port payload state) ...))"}|}

  @impl true
  def init(config, %{path: path}) do
    module = Body.module_name(path, "Lfe")
    {:ok, binary} = compile(module, Map.fetch!(config, "source"))
    Body.load(module, binary, "box.lfe")
    {:ok, [], %{module: module, user: Body.start(module, config)}}
  end

  @impl true
  def effect(_config), do: :io

  @impl true
  def migrate(_old, new, %{module: module} = state) do
    {:ok, binary} = compile(module, Map.fetch!(new, "source"))
    Body.load(module, binary, "box.lfe")
    {:ok, state}
  end

  @impl true
  defdelegate handle(port, payload, state), to: Body

  defp compile(module, source) do
    case :lfe_io.read_string(String.to_charlist(source)) do
      {:ok, forms} ->
        cond do
          Enum.any?(forms, &match?([:defmodule | _], &1)) ->
            {:error, "the source is the inside of a module, and may not define another"}

          not Enum.any?(forms, &match?([:defun, :handle | _], &1)) ->
            {:error, "the source defines no handle"}

          true ->
            compile_forms([[:defmodule, module, [:export, :all]] | forms], module)
        end

      {:error, {line, reader, description}} ->
        {:error, "line #{line}: #{IO.chardata_to_string(reader.format_error(description))}"}
    end
  end

  defp compile_forms(forms, module) do
    case :lfe_comp.forms(forms, [:binary, :return]) do
      {:ok, [{:ok, ^module, binary, _}], _warnings} ->
        {:ok, binary}

      {:error, per_module, errors, _warnings} ->
        all = for({:error, errors, _warnings} <- per_module, do: errors) ++ [errors]
        {:error, Body.first(Enum.flat_map(all, &problems/1))}
    end
  end

  # Forms that were read from text carry no lines: the compiler numbers them
  # in order instead, and the first is the `defmodule` the tool put there.
  defp problems(errors) do
    for {_file, infos} <- errors, {form, module, description} <- infos do
      "form #{form - 1}: #{IO.chardata_to_string(module.format_error(description))}"
    end
  end
end
