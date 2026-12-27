defmodule Rubedo.Kinds.DecisionTable do
  @moduledoc """
  A table of rules: the first row whose conditions all hold gives the answer.

      {"rules": [{"when": {"age": {"gte": 65}}, "then": {"discount": 20}},
                 {"when": {"member": true, "age": {"lt": 65}}, "then": {"discount": 10}}],
       "default": {"discount": 0}}

  Each message is a map. A condition on a key is a value the key must equal,
  or a map of tests, all of which must hold: `gt`, `gte`, `lt`, `lte`, `eq`,
  `in`. With no row matching and no `default`, the message is a failure the
  box expects.
  """
  @behaviour Rubedo.Core.Kind

  alias Rubedo.Core.Editor

  @tests ~w(gt gte lt lte eq in)

  @impl true
  def ports(_config), do: %{in: [%{name: "in", type: "map"}], out: [%{name: "out", type: "map"}]}

  @impl true
  def check(%{"rules" => rules} = config) when is_list(rules) do
    bad =
      Enum.find_index(rules, fn
        %{"when" => conditions, "then" => then} when is_map(conditions) and is_map(then) ->
          Enum.any?(conditions, fn
            {_key, %{} = tests} -> Enum.any?(Map.keys(tests), &(&1 not in @tests))
            _ -> false
          end)

        _ ->
          true
      end)

    cond do
      bad ->
        {:error,
         ~s|rule #{bad + 1} is {"when": {key: value or {test: value}}, "then": {...}}; tests are #{Enum.join(@tests, ", ")}|}

      is_map_key(config, "default") and not is_map(config["default"]) ->
        {:error, "default is a map"}

      true ->
        :ok
    end
  end

  def check(_), do: {:error, ~s|a decision table is {"rules": [{"when": {...}, "then": {...}}]}|}

  @impl true
  def init(config, _context), do: {:ok, [], config}

  @impl true
  def effect(_config), do: :pure

  @impl true
  def migrate(_old, new, _state), do: {:ok, new}

  @impl true
  def handle("in", message, %{"rules" => rules} = config) do
    case Enum.find(rules, &holds?(&1["when"], message)) do
      %{"then" => then} -> {:ok, [{:emit, "out", then}], config}
      nil when is_map_key(config, "default") -> {:ok, [{:emit, "out", config["default"]}], config}
      nil -> {:fail, "no rule matched", config}
    end
  end

  defp holds?(conditions, message) do
    Enum.all?(conditions, fn
      {key, %{} = tests} -> is_map_key(message, key) and Enum.all?(tests, &test(&1, message[key]))
      {key, value} -> is_map_key(message, key) and message[key] == value
    end)
  end

  defp test({"gt", limit}, value), do: is_number(value) and value > limit
  defp test({"gte", limit}, value), do: is_number(value) and value >= limit
  defp test({"lt", limit}, value), do: is_number(value) and value < limit
  defp test({"lte", limit}, value), do: is_number(value) and value <= limit
  defp test({"eq", wanted}, value), do: value == wanted
  defp test({"in", wanted}, value), do: value in wanted

  @impl true
  def editor(%{"rules" => rules} = config) do
    %{
      sections: [
        %{
          heading: "rules, first match wins",
          rows:
            for({rule, n} <- Enum.with_index(rules), do: Editor.row("#{n + 1}", ["rules", n], rule)) ++
              [Editor.row("+", ["rules", :new], nil)]
        },
        %{
          heading: "when no rule matches",
          rows: [Editor.row("default", ["default"], Map.get(config, "default"))]
        }
      ]
    }
  end
end
