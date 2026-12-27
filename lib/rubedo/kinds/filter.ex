defmodule Rubedo.Kinds.Filter do
  @moduledoc """
  Sends each number one of two ways: `{"test": "gt", "arg": 10}`.

  What passes the test leaves on `out`, what does not leaves on `rejected`.
  `test` is `gt`, `lt`, `eq`, `even` or `odd`; the last two take no `arg`.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(_config), do: %{in: [%{name: "in"}], out: [%{name: "out"}, %{name: "rejected"}]}

  @impl true
  def check(%{"test" => test}) when test in ~w(even odd), do: :ok
  def check(%{"test" => test, "arg" => arg}) when test in ~w(gt lt eq) and is_number(arg), do: :ok

  def check(_),
    do:
      {:error,
       ~s(filter is {"test": "gt" | "lt" | "eq", "arg": number} or {"test": "even" | "odd"})}

  @impl true
  def init(config, _context), do: {:ok, [], {Map.fetch!(config, "test"), Map.get(config, "arg")}}

  @impl true
  def effect(_config), do: :pure

  @impl true
  def migrate(_old, new, _state), do: {:ok, {Map.fetch!(new, "test"), Map.get(new, "arg")}}

  @doc "Whether `n` passes a test written as this kind's config."
  def passes?(%{"test" => test} = config, n),
    do: is_number(n) and passes?(test, n, Map.get(config, "arg"))

  @impl true
  def handle("in", n, {test, arg} = state) when is_number(n) do
    port = if passes?(test, n, arg), do: "out", else: "rejected"
    {:ok, [{:emit, port, n}], state}
  end

  def handle("in", _other, state), do: {:fail, "not a number", state}

  defp passes?("gt", n, arg), do: n > arg
  defp passes?("lt", n, arg), do: n < arg
  defp passes?("eq", n, arg), do: n == arg
  defp passes?("even", n, _), do: is_integer(n) and rem(n, 2) == 0
  defp passes?("odd", n, _), do: is_integer(n) and rem(n, 2) != 0
end
