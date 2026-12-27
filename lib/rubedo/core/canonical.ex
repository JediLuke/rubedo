defmodule Rubedo.Core.Canonical do
  @moduledoc """
  Plain data as JSON text that is the same every time.

  Keys are sorted and the layout is fixed, so two files that say the same
  thing are the same bytes, and a change to one box is a change to a few
  lines near that box.
  """

  @type data ::
          nil | boolean | number | binary | [data] | %{optional(binary) => data}

  @spec encode(data) :: binary
  def encode(data), do: IO.iodata_to_binary([value(data, 0), ?\n])

  defp value(nil, _), do: "null"
  defp value(true, _), do: "true"
  defp value(false, _), do: "false"
  defp value(n, _) when is_integer(n), do: Integer.to_string(n)
  defp value(n, _) when is_float(n), do: Float.to_string(n)
  defp value(s, _) when is_binary(s), do: string(s)

  defp value([], _), do: "[]"

  defp value(list, depth) when is_list(list) do
    if Enum.all?(list, &scalar?/1) do
      [?[, Enum.map_intersperse(list, ", ", &value(&1, depth)), ?]]
    else
      inner = Enum.map_intersperse(list, ",\n", &[indent(depth + 1), value(&1, depth + 1)])
      ["[\n", inner, ?\n, indent(depth), ?]]
    end
  end

  defp value(map, _) when map == %{}, do: "{}"

  defp value(map, depth) when is_map(map) do
    inner =
      map
      |> Enum.sort()
      |> Enum.map_intersperse(",\n", fn {key, val} when is_binary(key) ->
        [indent(depth + 1), string(key), ": ", value(val, depth + 1)]
      end)

    ["{\n", inner, ?\n, indent(depth), ?}]
  end

  defp scalar?(term), do: not is_list(term) and not is_map(term)

  defp indent(depth), do: String.duplicate("  ", depth)

  defp string(s), do: [?", escape(s, []), ?"]

  defp escape(<<>>, acc), do: Enum.reverse(acc)
  defp escape(<<?", rest::binary>>, acc), do: escape(rest, ["\\\"" | acc])
  defp escape(<<?\\, rest::binary>>, acc), do: escape(rest, ["\\\\" | acc])
  defp escape(<<?\n, rest::binary>>, acc), do: escape(rest, ["\\n" | acc])
  defp escape(<<?\r, rest::binary>>, acc), do: escape(rest, ["\\r" | acc])
  defp escape(<<?\t, rest::binary>>, acc), do: escape(rest, ["\\t" | acc])

  defp escape(<<c, rest::binary>>, acc) when c < 0x20 do
    hex = c |> Integer.to_string(16) |> String.pad_leading(4, "0")
    escape(rest, ["\\u" <> hex | acc])
  end

  defp escape(<<c::utf8, rest::binary>>, acc), do: escape(rest, [<<c::utf8>> | acc])
end
