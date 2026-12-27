defmodule Rubedo.Kinds.Expect do
  @moduledoc """
  Says what should arrive, and after a test says whether it did.

      {"equals": [2, 4, 6]}                    exactly these, in this order
      {"count": 3}                             this many, whatever they are
      {"each": {"test": "gt", "arg": 0}}       every one passes the test
      {"none": true}                           nothing at all

  More than one of these may be given; all must hold. The tests are those of
  the `filter` kind.
  """
  @behaviour Rubedo.Core.Kind

  @keys ~w(equals count each none)

  @impl true
  def ports(_config), do: %{in: [%{name: "in", merge: true}], out: []}

  @impl true
  def check(config) do
    cond do
      not Enum.any?(@keys, &is_map_key(config, &1)) ->
        {:error, "expect needs one of equals, count, each or none"}

      is_map_key(config, "each") and Rubedo.Kinds.Filter.check(config["each"]) != :ok ->
        Rubedo.Kinds.Filter.check(config["each"])

      true ->
        :ok
    end
  end

  @impl true
  def init(config, _context), do: {:ok, [], %{config: config, seen: []}}

  @impl true
  def handle("in", payload, state), do: {:ok, [], %{state | seen: [payload | state.seen]}}

  @impl true
  def verdict(%{config: config, seen: seen}) do
    seen = Enum.reverse(seen)

    Enum.find_value(@keys, :ok, fn key ->
      with {:ok, wanted} <- Map.fetch(config, key),
           {:error, _} = wrong <- judge(key, wanted, seen) do
        wrong
      else
        _ -> nil
      end
    end)
  end

  defp judge("equals", wanted, seen) do
    if seen == wanted, do: :ok, else: {:error, "expected #{inspect(wanted)}, saw #{inspect(seen)}"}
  end

  defp judge("count", wanted, seen) do
    if length(seen) == wanted,
      do: :ok,
      else: {:error, "expected #{wanted} messages, saw #{length(seen)}: #{inspect(seen, limit: 8)}"}
  end

  defp judge("none", true, []), do: :ok
  defp judge("none", true, seen), do: {:error, "expected nothing, saw #{inspect(seen, limit: 8)}"}

  defp judge("each", test, seen) do
    case Enum.reject(seen, &Rubedo.Kinds.Filter.passes?(test, &1)) do
      [] -> :ok
      wrong -> {:error, "#{inspect(wrong, limit: 8)} did not pass #{inspect(test)}"}
    end
  end
end
