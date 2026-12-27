defmodule Rubedo.Kinds.Inject do
  @moduledoc """
  Puts messages into a graph.

      {"payload": "hello"}                   one message, when the graph starts
      {"every_ms": 500}                      0, 1, 2, ... every half second
      {"every_ms": 100, "count": 10}         ten of them, then no more

      {"payloads": [3, 1, 2]}                these three, in order, at the start
      {"payloads": [3, 1, 2], "every_ms": 5} the same, 5 ms apart

  With no `payload`, the message is the number of messages sent before it.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(_config), do: %{in: [], out: [%{name: "out"}]}

  @impl true
  def check(config) do
    every = Map.get(config, "every_ms")
    count = Map.get(config, "count")
    payloads = Map.get(config, "payloads")

    cond do
      not (is_nil(payloads) or is_list(payloads)) ->
        {:error, "payloads is a list of messages"}

      not (is_nil(every) or (is_integer(every) and every > 0)) ->
        {:error, "every_ms is a whole number of milliseconds above zero"}

      not (is_nil(count) or (is_integer(count) and count > 0)) ->
        {:error, "count is a whole number above zero"}

      true ->
        :ok
    end
  end

  @impl true
  def init(config, _context) do
    state = %{
      sent: 0,
      payload: Map.fetch(config, "payload"),
      every: Map.get(config, "every_ms"),
      count: Map.get(config, "count"),
      rest: Map.get(config, "payloads")
    }

    {:ok, [{:timer, :tick, 0}], state}
  end

  @impl true
  def effect(_config), do: :io

  # a list of messages: one each time, until there are no more
  @impl true
  def handle_timer(:tick, %{rest: []} = state), do: {:ok, [], state}

  def handle_timer(:tick, %{rest: [payload | rest], sent: sent} = state) do
    state = %{state | rest: rest, sent: sent + 1}
    again = if rest == [], do: [], else: [{:timer, :tick, state.every || 0}]
    {:ok, [{:emit, "out", payload} | again], state}
  end

  def handle_timer(:tick, %{sent: sent} = state) do
    payload =
      case state.payload do
        {:ok, payload} -> payload
        :error -> sent
      end

    state = %{state | sent: sent + 1}
    {:ok, [{:emit, "out", payload} | again(state)], state}
  end

  # once, with no interval; otherwise until the count is reached
  defp again(%{every: nil}), do: []
  defp again(%{count: count, sent: sent}) when is_integer(count) and sent >= count, do: []
  defp again(%{every: every}), do: [{:timer, :tick, every}]
end
