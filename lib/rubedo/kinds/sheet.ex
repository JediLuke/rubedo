defmodule Rubedo.Kinds.Sheet do
  @moduledoc """
  A small spreadsheet: named cells, some fed from outside, some worked out.

      {"inputs": ["price", "qty"],
       "cells": {"net": "=price * qty", "tax": "=net * 0.2", "total": "=net + tax"},
       "outputs": ["total"]}

  Each input is an input port and a cell of the same name; each output is a
  cell with an output port. A cell is a constant, or a formula beginning
  `=` over the names of other cells.

  When an input changes, only the cells that depend on it are worked out
  again, in an order that has every cell after the ones it reads, and an
  output is sent only if its value changed. A cell that reads an input that
  has not arrived yet has no value, and neither has anything that reads it.

  Cells have names, not grid addresses. A formula cannot refer to itself,
  directly or round a loop, and that is refused before anything runs. A
  formula that goes wrong (division by zero) makes the message that caused
  it a failure the box expects; it is never papered over with a blank.

  Formulas: numbers, names, `+ - * /`, brackets, comparisons
  (`> < >= <= == !=`), and `min`, `max`, `abs`, `round`, `if(test, a, b)`.
  """
  @behaviour Rubedo.Core.Kind

  alias Rubedo.Core.Editor
  alias Rubedo.Kinds.Sheet.Formula

  @impl true
  def ports(config) do
    %{
      in: for(name <- Map.get(config, "inputs", []), do: %{name: name, type: "number"}),
      out: for(name <- Map.get(config, "outputs", []), do: %{name: name})
    }
  end

  @impl true
  def check(%{"cells" => cells} = config) when is_map(cells) do
    inputs = Map.get(config, "inputs", [])
    outputs = Map.get(config, "outputs", [])

    with true <-
           (is_list(inputs) and is_list(outputs)) ||
             {:error, "inputs and outputs are lists of cell names"},
         {:ok, parsed} <- parse(cells),
         names = inputs ++ Map.keys(cells),
         nil <-
           Enum.find_value(parsed, fn {cell, ast} ->
             unknown = Enum.find(Formula.refs(ast), &(&1 not in names))
             unknown && {:error, "#{cell} reads #{unknown}, which is not a cell"}
           end),
         nil <-
           Enum.find_value(
             inputs,
             &(is_map_key(cells, &1) && {:error, "#{&1} is an input and cannot also be a cell"})
           ),
         nil <-
           Enum.find_value(
             outputs,
             &(&1 not in names && {:error, "the output #{&1} is not a cell"})
           ),
         {:ok, _order} <- order(parsed) do
      :ok
    end
  end

  def check(_),
    do:
      {:error,
       ~s|a sheet is {"inputs": [...], "cells": {name: number or "=formula"}, "outputs": [...]}|}

  defp parse(cells) do
    Enum.reduce_while(Enum.sort(cells), {:ok, %{}}, fn {name, cell}, {:ok, acc} ->
      case cell do
        "=" <> formula ->
          case Formula.parse(formula) do
            {:ok, ast} -> {:cont, {:ok, Map.put(acc, name, ast)}}
            {:error, why} -> {:halt, {:error, "#{name}: #{why}"}}
          end

        constant when is_number(constant) or is_boolean(constant) ->
          {:cont, {:ok, Map.put(acc, name, {:num, constant})}}

        _ ->
          {:halt, {:error, ~s|#{name} is a number, or a formula beginning "="|}}
      end
    end)
  end

  # The cells in an order that has each after everything it reads.
  defp order(parsed) do
    reads =
      Map.new(parsed, fn {name, ast} ->
        {name, Enum.filter(Formula.refs(ast), &is_map_key(parsed, &1))}
      end)

    sort(Enum.sort(Map.keys(reads)), reads, [], [])
  end

  defp sort([], _reads, done, _trail), do: {:ok, done}

  defp sort([name | rest], reads, done, trail) do
    cond do
      name in done ->
        sort(rest, reads, done, trail)

      name in trail ->
        loop = [name | Enum.reverse([name | Enum.take_while(trail, &(&1 != name))])]
        {:error, "the cells go round in a loop: #{Enum.join(loop, " -> ")}"}

      true ->
        with {:ok, done} <- sort(Map.fetch!(reads, name), reads, done, [name | trail]) do
          sort(rest, reads, done ++ [name], trail)
        end
    end
  end

  @impl true
  def init(config, _context), do: {:ok, [], build(config, %{})}

  # carry over the inputs that are still inputs
  @impl true
  def migrate(_old, new, %{values: values}) do
    {:ok, build(new, Map.take(values, Map.get(new, "inputs", [])))}
  end

  defp build(config, inputs) do
    {:ok, parsed} = parse(config["cells"])
    {:ok, order} = order(parsed)

    state = %{
      parsed: parsed,
      order: order,
      outputs: Map.get(config, "outputs", []),
      values: inputs,
      sent: %{}
    }

    {:ok, values} = recalculate(state, order)
    %{state | values: values}
  end

  @impl true
  def handle(port, value, state) when is_number(value) do
    if Map.get(state.values, port) == value do
      # nothing changed, so nothing that reads it can have
      {:ok, [], state}
    else
      state = %{state | values: Map.put(state.values, port, value)}

      case recalculate(state, dependents(state, port)) do
        {:ok, values} ->
          changed =
            for name <- state.outputs,
                {:ok, v} <- [Map.fetch(values, name)],
                Map.get(state.sent, name) != {:sent, v},
                do: {name, v}

          sent =
            Enum.reduce(changed, state.sent, fn {name, v}, sent ->
              Map.put(sent, name, {:sent, v})
            end)

          {:ok, for({name, v} <- changed, do: {:emit, name, v}),
           %{state | values: values, sent: sent}}

        {:error, why} ->
          {:fail, why, state}
      end
    end
  end

  # the cells that read `name`, at any remove, in the order to work them out
  defp dependents(%{parsed: parsed, order: order}, name) do
    Enum.reduce(order, {[], MapSet.new([name])}, fn cell, {acc, dirty} ->
      if Enum.any?(Formula.refs(parsed[cell]), &(&1 in dirty)),
        do: {[cell | acc], MapSet.put(dirty, cell)},
        else: {acc, dirty}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp recalculate(%{parsed: parsed, values: values}, cells) do
    Enum.reduce_while(cells, {:ok, values}, fn cell, {:ok, values} ->
      case Formula.eval(parsed[cell], values) do
        {:ok, value} -> {:cont, {:ok, Map.put(values, cell, value)}}
        :unknown -> {:cont, {:ok, Map.delete(values, cell)}}
        {:error, why} -> {:halt, {:error, "#{cell}: #{why}"}}
      end
    end)
  end

  @impl true
  def editor(config) do
    cells = Map.get(config, "cells", %{})

    %{
      sections: [
        %{
          heading: "inputs and outputs",
          rows: [
            Editor.row("inputs", ["inputs"], Map.get(config, "inputs", [])),
            Editor.row("outputs", ["outputs"], Map.get(config, "outputs", []))
          ]
        },
        %{
          heading: "cells",
          rows:
            for({name, cell} <- Enum.sort(cells)) do
              if is_binary(cell),
                do: %{label: name, at: ["cells", name], value: cell, as: :text},
                else: Editor.row(name, ["cells", name], cell)
            end
        }
      ]
    }
  end
end

defmodule Rubedo.Kinds.Sheet.Formula do
  @moduledoc "The formulas of a sheet: read them, list what they read, work them out."

  @type ast ::
          {:num, number | boolean}
          | {:ref, binary}
          | {:neg, ast}
          | {:op, binary, ast, ast}
          | {:call, binary, [ast]}

  @functions %{"min" => 2, "max" => 2, "abs" => 1, "round" => 1, "if" => 3}

  @spec parse(binary) :: {:ok, ast} | {:error, binary}
  def parse(text) do
    with {:ok, tokens} <- tokens(text, []),
         {:ok, ast, []} <- compare(tokens) do
      {:ok, ast}
    else
      {:ok, _ast, [token | _]} -> {:error, "did not expect #{show(token)}"}
      {:error, _} = error -> error
    end
  end

  defp show({_kind, text}), do: inspect(text)
  defp show(text), do: inspect(text)

  defp tokens("", acc), do: {:ok, Enum.reverse(acc)}

  defp tokens(text, acc) do
    cond do
      match = Regex.run(~r/^\s+/, text) ->
        tokens(after_match(text, match), acc)

      match = Regex.run(~r/^\d+(\.\d+)?/, text) ->
        tokens(after_match(text, match), [{:num, number(hd(match))} | acc])

      match = Regex.run(~r/^[A-Za-z_][A-Za-z0-9_]*/, text) ->
        tokens(after_match(text, match), [{:name, hd(match)} | acc])

      match = Regex.run(~r/^(>=|<=|==|!=|[-+*\/()<>,])/, text) ->
        tokens(after_match(text, match), [hd(match) | acc])

      true ->
        {:error, "cannot read #{inspect(String.slice(text, 0, 8))}"}
    end
  end

  defp after_match(text, [whole | _]),
    do: binary_part(text, byte_size(whole), byte_size(text) - byte_size(whole))

  defp number(text),
    do: if(String.contains?(text, "."), do: String.to_float(text), else: String.to_integer(text))

  defp compare(tokens) do
    with {:ok, left, rest} <- sum(tokens) do
      case rest do
        [op | rest] when op in ~w(> < >= <= == !=) ->
          with {:ok, right, rest} <- sum(rest), do: {:ok, {:op, op, left, right}, rest}

        _ ->
          {:ok, left, rest}
      end
    end
  end

  defp sum(tokens),
    do: with({:ok, left, rest} <- product(tokens), do: more(left, rest, ~w(+ -), &product/1))

  defp product(tokens),
    do: with({:ok, left, rest} <- unary(tokens), do: more(left, rest, ~w(* /), &unary/1))

  defp more(left, [op | rest], ops, next) when is_binary(op) do
    if op in ops do
      with {:ok, right, rest} <- next.(rest), do: more({:op, op, left, right}, rest, ops, next)
    else
      {:ok, left, [op | rest]}
    end
  end

  defp more(left, rest, _ops, _next), do: {:ok, left, rest}

  defp unary(["-" | rest]), do: with({:ok, ast, rest} <- unary(rest), do: {:ok, {:neg, ast}, rest})
  defp unary(tokens), do: primary(tokens)

  defp primary([{:num, n} | rest]), do: {:ok, {:num, n}, rest}

  defp primary([{:name, name}, "(" | rest]) do
    with {:ok, args, rest} <- args(rest, []) do
      case @functions do
        %{^name => arity} when arity == length(args) -> {:ok, {:call, name, args}, rest}
        %{^name => arity} -> {:error, "#{name} takes #{arity}, not #{length(args)}"}
        _ -> {:error, "there is no function named #{name}"}
      end
    end
  end

  defp primary([{:name, name} | rest]), do: {:ok, {:ref, name}, rest}

  defp primary(["(" | rest]) do
    case compare(rest) do
      {:ok, ast, [")" | rest]} -> {:ok, ast, rest}
      {:ok, _ast, _} -> {:error, "a bracket is not closed"}
      error -> error
    end
  end

  defp primary([token | _]), do: {:error, "did not expect #{show(token)}"}
  defp primary([]), do: {:error, "the formula stops short"}

  defp args(tokens, acc) do
    with {:ok, ast, rest} <- compare(tokens) do
      case rest do
        ["," | rest] -> args(rest, [ast | acc])
        [")" | rest] -> {:ok, Enum.reverse([ast | acc]), rest}
        _ -> {:error, "a bracket is not closed"}
      end
    end
  end

  @doc "The names a formula reads."
  @spec refs(ast) :: [binary]
  def refs({:num, _}), do: []
  def refs({:ref, name}), do: [name]
  def refs({:neg, ast}), do: refs(ast)
  def refs({:op, _, a, b}), do: Enum.uniq(refs(a) ++ refs(b))
  def refs({:call, _, args}), do: args |> Enum.flat_map(&refs/1) |> Enum.uniq()

  @doc "Work a formula out. `:unknown` when it reads a cell that has no value yet."
  @spec eval(ast, %{binary => term}) :: {:ok, term} | :unknown | {:error, binary}
  def eval({:num, n}, _values), do: {:ok, n}

  def eval({:ref, name}, values) do
    case values do
      %{^name => value} -> {:ok, value}
      _ -> :unknown
    end
  end

  def eval({:neg, ast}, values), do: with({:ok, v} <- eval(ast, values), do: number(v, &(-&1)))

  def eval({:op, op, a, b}, values) do
    with {:ok, x} <- eval(a, values), {:ok, y} <- eval(b, values), do: apply_op(op, x, y)
  end

  # `if` works out only the side it takes
  def eval({:call, "if", [test, a, b]}, values) do
    with {:ok, t} <- eval(test, values) do
      case t do
        true -> eval(a, values)
        false -> eval(b, values)
        _ -> {:error, "if needs a test, and was given #{inspect(t)}"}
      end
    end
  end

  def eval({:call, name, args}, values) do
    case Enum.reduce_while(args, {:ok, []}, fn arg, {:ok, acc} ->
           case eval(arg, values) do
             {:ok, v} when is_number(v) -> {:cont, {:ok, acc ++ [v]}}
             {:ok, v} -> {:halt, {:error, "#{name} works on numbers, and was given #{inspect(v)}"}}
             other -> {:halt, other}
           end
         end) do
      {:ok, [a, b]} when name == "min" -> {:ok, min(a, b)}
      {:ok, [a, b]} when name == "max" -> {:ok, max(a, b)}
      {:ok, [a]} when name == "abs" -> {:ok, abs(a)}
      {:ok, [a]} when name == "round" -> {:ok, round(a)}
      other -> other
    end
  end

  defp number(v, fun) when is_number(v), do: {:ok, fun.(v)}
  defp number(v, _fun), do: {:error, "arithmetic on #{inspect(v)}"}

  defp apply_op(op, x, y) when op in ~w(+ - * /) and not (is_number(x) and is_number(y)) do
    {:error, "arithmetic on #{inspect(if(is_number(x), do: y, else: x))}"}
  end

  defp apply_op("+", x, y), do: {:ok, x + y}
  defp apply_op("-", x, y), do: {:ok, x - y}
  defp apply_op("*", x, y), do: {:ok, x * y}
  defp apply_op("/", _x, y) when y == 0, do: {:error, "division by zero"}
  defp apply_op("/", x, y), do: {:ok, x / y}
  defp apply_op(">", x, y), do: {:ok, x > y}
  defp apply_op("<", x, y), do: {:ok, x < y}
  defp apply_op(">=", x, y), do: {:ok, x >= y}
  defp apply_op("<=", x, y), do: {:ok, x <= y}
  defp apply_op("==", x, y), do: {:ok, x == y}
  defp apply_op("!=", x, y), do: {:ok, x != y}
end
