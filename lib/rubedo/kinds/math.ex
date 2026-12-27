defmodule Rubedo.Kinds.Math do
  @moduledoc """
  Arithmetic on each number that arrives: `{"op": "mul", "arg": 2}`.

  `op` is `add`, `sub`, `mul` or `div`. Something that is not a number is a
  failure the box expects, and leaves on its `fail` port.
  """
  @behaviour Rubedo.Core.Kind

  @ops ~w(add sub mul div)

  @impl true
  def ports(_config), do: %{in: [%{name: "in"}], out: [%{name: "out"}]}

  @impl true
  def check(%{"op" => "div", "arg" => arg}) when arg == 0, do: {:error, "cannot divide by zero"}
  def check(%{"op" => op, "arg" => arg}) when op in @ops and is_number(arg), do: :ok
  def check(_), do: {:error, ~s(math is {"op": "add" | "sub" | "mul" | "div", "arg": number})}

  @impl true
  def init(%{"op" => op, "arg" => arg}, _context), do: {:ok, [], {op, arg}}

  @impl true
  def effect(_config), do: :pure

  @impl true
  def migrate(_old, %{"op" => op, "arg" => arg}, _state), do: {:ok, {op, arg}}

  @impl true
  def handle("in", n, {op, arg} = state) when is_number(n) do
    {:ok, [{:emit, "out", apply_op(op, n, arg)}], state}
  end

  def handle("in", _other, state), do: {:fail, "not a number", state}

  defp apply_op("add", n, arg), do: n + arg
  defp apply_op("sub", n, arg), do: n - arg
  defp apply_op("mul", n, arg), do: n * arg
  defp apply_op("div", n, arg), do: n / arg
end
