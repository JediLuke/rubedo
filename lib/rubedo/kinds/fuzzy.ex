defmodule Rubedo.Kinds.Fuzzy do
  @moduledoc """
  A fuzzy controller: rules in words over numbers.

      {"inputs": {"temp": {"range": [0, 40],
                           "sets": {"cold": [0, 0, 20], "warm": [10, 20, 30], "hot": [20, 40, 40]}}},
       "output": {"name": "fan", "range": [0, 100],
                  "sets": {"low": [0, 0, 50], "high": [50, 100, 100]}},
       "rules": [{"if": {"temp": "cold"}, "then": "low"},
                 {"if": {"temp": "hot"}, "then": "high"}]}

  A set is a triangle `[left, peak, right]`; a peak at an end makes a
  shoulder that stays full beyond it. There is an input port for each
  input. The box remembers the last value on each, and once it has heard
  from all of them, each new value puts a crisp answer on the output port.

  The method is Mamdani's: a rule fires as strongly as the weakest of its
  conditions, each rule clips its output set at that strength, the clipped
  sets are laid over each other, and the answer is the centre of what
  results. When no rule fires at all there is no centre, and that is a
  failure the box expects.
  """
  @behaviour Rubedo.Core.Kind

  alias Rubedo.Core.Editor

  @steps 200

  @impl true
  def ports(%{"inputs" => inputs, "output" => %{"name" => out}}) do
    %{
      in: for(name <- Enum.sort(Map.keys(inputs)), do: %{name: name, type: "number"}),
      out: [%{name: out, type: "number"}]
    }
  end

  @impl true
  def check(%{"inputs" => inputs, "output" => %{"name" => name} = output, "rules" => rules})
      when is_map(inputs) and map_size(inputs) > 0 and is_binary(name) and is_list(rules) do
    with :ok <- each(Map.to_list(inputs) ++ [{name, output}], &variable/1) do
      each(Enum.with_index(rules, 1), &rule(&1, inputs, output))
    end
  end

  def check(_),
    do:
      {:error,
       ~s|fuzzy is {"inputs": {name: {"range", "sets"}}, "output": {"name", "range", "sets"}, "rules": [...]}|}

  defp each(items, fun), do: Enum.find_value(items, :ok, &with(:ok <- fun.(&1), do: nil))

  defp variable({name, %{"range" => [low, high], "sets" => sets}})
       when is_number(low) and is_number(high) and low < high and is_map(sets) and
              map_size(sets) > 0 do
    each(Map.to_list(sets), fn
      {_set, [a, b, c]} when is_number(a) and is_number(b) and is_number(c) and a <= b and b <= c ->
        :ok

      {set, _} ->
        {:error, "#{name}.#{set} is a triangle [left, peak, right], left to right"}
    end)
  end

  defp variable({name, _}),
    do: {:error, ~s|#{name} needs {"range": [low, high], "sets": {name: [left, peak, right]}}|}

  defp rule({%{"if" => conditions, "then" => then}, n}, inputs, %{"sets" => out_sets})
       when is_map(conditions) and map_size(conditions) > 0 do
    cond do
      not is_map_key(out_sets, then) ->
        {:error, "rule #{n}: the output has no set named #{inspect(then)}"}

      bad =
          Enum.find(conditions, fn {input, set} ->
            not match?(%{^input => %{"sets" => %{^set => _}}}, inputs)
          end) ->
        {input, set} = bad
        {:error, "rule #{n}: there is no #{input} that is #{inspect(set)}"}

      true ->
        :ok
    end
  end

  defp rule({_, n}, _inputs, _output),
    do: {:error, ~s|rule #{n} is {"if": {input: set}, "then": set}|}

  @impl true
  def init(config, _context), do: {:ok, [], %{config: config, values: %{}}}

  @impl true
  def migrate(_old, new, state),
    do: {:ok, %{state | config: new, values: Map.take(state.values, Map.keys(new["inputs"]))}}

  @impl true
  def handle(port, value, %{config: config} = state) when is_number(value) do
    values = Map.put(state.values, port, value)
    state = %{state | values: values}

    if map_size(values) < map_size(config["inputs"]) do
      {:ok, [], state}
    else
      case infer(config, values) do
        {:ok, answer} -> {:ok, [{:emit, config["output"]["name"], answer}], state}
        :none -> {:fail, "no rule fired", state}
      end
    end
  end

  @doc "The crisp answer for these input values, or `:none` when no rule fires."
  def infer(
        %{
          "inputs" => inputs,
          "output" => %{"range" => [low, high], "sets" => out_sets},
          "rules" => rules
        },
        values
      ) do
    fired =
      for %{"if" => conditions, "then" => then} <- rules do
        strength =
          conditions
          |> Enum.map(fn {input, set} ->
            membership(Map.fetch!(values, input), inputs[input]["sets"][set])
          end)
          |> Enum.min()

        {strength, Map.fetch!(out_sets, then)}
      end

    {area, moment} =
      Enum.reduce(0..@steps, {0.0, 0.0}, fn step, {area, moment} ->
        y = low + (high - low) * step / @steps

        height =
          fired
          |> Enum.map(fn {strength, set} -> min(strength, membership(y, set)) end)
          |> Enum.max(fn -> 0.0 end)

        {area + height, moment + height * y}
      end)

    if area == 0.0, do: :none, else: {:ok, Float.round(moment / area, 3)}
  end

  @doc "How far `x` belongs to the triangle `[left, peak, right]`: 0 to 1."
  def membership(x, [a, b, c]) do
    cond do
      x <= a -> if a == b, do: 1.0, else: 0.0
      x >= c -> if b == c, do: 1.0, else: 0.0
      x < b -> (x - a) / (b - a)
      x == b -> 1.0
      true -> (c - x) / (c - b)
    end
  end

  @impl true
  def editor(%{"inputs" => inputs, "output" => output, "rules" => rules}) do
    sets = fn at, variable ->
      [Editor.row("range", at ++ ["range"], variable["range"])] ++
        for {set, triangle} <- Enum.sort(variable["sets"]),
            do: Editor.row(set, at ++ ["sets", set], triangle)
    end

    plot = fn label, %{"range" => [low, high], "sets" => sets} ->
      %{
        label: label,
        range: {low, high},
        sets: for({set, [a, b, c]} <- Enum.sort(sets), do: {set, shape(a, b, c, low, high)})
      }
    end

    %{
      sections:
        for(
          {name, variable} <- Enum.sort(inputs),
          do: %{heading: "input #{name}", rows: sets.(["inputs", name], variable)}
        ) ++
          [
            %{heading: "output #{output["name"]}", rows: sets.(["output"], output)},
            %{
              heading: "rules",
              rows:
                for(
                  {rule, n} <- Enum.with_index(rules),
                  do: Editor.row("#{n + 1}", ["rules", n], rule)
                ) ++
                  [Editor.row("+", ["rules", :new], nil)]
            }
          ],
      plots:
        for({name, variable} <- Enum.sort(inputs), do: plot.(name, variable)) ++
          [plot.(output["name"], output)]
    }
  end

  # the outline of a set across the whole range, shoulders and all
  defp shape(a, b, c, low, high) do
    left = if a == b, do: [[low, 1], [b, 1]], else: [[low, 0], [a, 0], [b, 1]]
    right = if b == c, do: [[high, 1]], else: [[c, 0], [high, 0]]
    left ++ right
  end
end
