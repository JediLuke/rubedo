defmodule Rubedo.Kinds.Erlang do
  @moduledoc """
  A box whose inside is Erlang.

      {"source": "handle(<<\\"in\\">>, N, State) -> {ok, [{emit, <<\\"out\\">>, N * 2}], State}."}

  `source` is the functions of a module, without the `-module` line: the
  tool names the module. It defines `handle/3` and may define `init/1`. See
  `Rubedo.Kinds.Body` for the contract, and `Rubedo.Kinds.Code` for what
  happens when the source changes while the graph runs.

  This is not a sandbox.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def language, do: "erlang"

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

  def check(_), do: {:error, ~s|erlang needs {"source": "handle(Port, Payload, State) -> ..."}|}

  @impl true
  def init(config, %{path: path}) do
    module = Body.module_name(path, "Erl")
    {:ok, binary} = compile(module, Map.fetch!(config, "source"))
    Body.load(module, binary, "box.erl")
    {:ok, [], %{module: module, user: Body.start(module, config)}}
  end

  @impl true
  def effect(_config), do: :io

  @impl true
  def migrate(_old, new, %{module: module} = state) do
    {:ok, binary} = compile(module, Map.fetch!(new, "source"))
    Body.load(module, binary, "box.erl")
    {:ok, state}
  end

  @impl true
  defdelegate handle(port, payload, state), to: Body

  # text -> tokens -> one form per full stop -> a module of the name we choose
  defp compile(module, source) do
    with {:ok, forms} <- forms(source) do
      head = [
        {:attribute, 1, :module, module},
        {:attribute, 1, :compile, [:export_all, :nowarn_export_all]}
      ]

      case :compile.forms(head ++ forms, [:binary, :return_errors, :return_warnings]) do
        {:ok, ^module, binary, _warnings} ->
          if has_handle?(forms), do: {:ok, binary}, else: {:error, "the source defines no handle/3"}

        {:error, errors, _warnings} ->
          {:error, Body.first(Body.diagnostics(errors))}
      end
    end
  end

  defp has_handle?(forms), do: Enum.any?(forms, &match?({:function, _, :handle, 3, _}, &1))

  defp forms(source) do
    case :erl_scan.string(String.to_charlist(source), 1) do
      {:ok, tokens, _end} ->
        tokens
        |> Enum.chunk_while(
          [],
          fn token, acc ->
            if match?({:dot, _}, token),
              do: {:cont, Enum.reverse([token | acc]), []},
              else: {:cont, [token | acc]}
          end,
          fn
            [] -> {:cont, []}
            acc -> {:cont, Enum.reverse(acc), []}
          end
        )
        |> Enum.reduce_while({:ok, []}, fn tokens, {:ok, forms} ->
          case :erl_parse.parse_form(tokens) do
            {:ok, form} -> {:cont, {:ok, forms ++ [form]}}
            {:error, info} -> {:halt, {:error, Body.first(Body.diagnostics([{"box.erl", [info]}]))}}
          end
        end)

      {:error, info, _end} ->
        {:error, Body.first(Body.diagnostics([{"box.erl", [info]}]))}
    end
  end
end
