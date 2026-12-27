defmodule Rubedo.Core.Editor do
  @moduledoc """
  What a box shows when it is opened to be set up.

  Every kind has one. A kind that says nothing gets a row for each key of
  its config. A kind with an editor of its own (`editor/1`) lays its config
  out as it sees fit: headings, rows, and pictures.

      %{title: "fuzzy",
        sections: [%{heading: "rules", rows: [%{label: "1", at: ["rules", 0], value: ..., as: :json}]}],
        plots: [%{label: "temp", range: {0, 40}, sets: [{"cold", [0, 0, 20]}]}]}

  A row's `at` is where its value lives in the config: a list of keys and
  list positions. `:new` as the last step means "one past the end of the
  list". `as` says how the value is edited: `:json`, or as plain text on one
  line (`:text`), or as plain text on many (`:code`).

  A kind whose config holds a program (`language/0`) opens onto the program:
  `code` is its language and its source, and `problem` is what the kind says
  is wrong with it, if anything is.

      %{title: "elixir", sections: [...], plots: [],
        code: %{language: "elixir", source: "def handle(...", at: ["source"]},
        problem: "line 2: syntax error before: end"}
  """

  alias Rubedo.Core.Kind

  @type row :: %{label: binary, at: [term], value: term, as: :json | :text | :code}
  @type code :: %{language: binary, source: binary, at: [term]}
  @type t :: %{
          title: binary,
          sections: [%{heading: binary, rows: [row]}],
          plots: [map],
          code: code | nil,
          problem: binary | nil
        }

  @spec for(binary, module, map) :: t
  def for(kind, module, config) do
    blank = %{title: kind, sections: [], plots: [], code: nil, problem: nil}
    plain = %{blank | sections: [%{heading: "config", rows: plain(config)}]}

    cond do
      Kind.has?(module, :editor, 1) and Kind.check(module, config) == :ok ->
        Map.merge(blank, module.editor(config))

      Kind.has?(module, :language, 0) and is_binary(config["source"]) ->
        code = %{language: module.language(), source: config["source"], at: ["source"]}
        %{plain | code: code, problem: problem(module, config)}

      true ->
        plain
    end
  end

  defp problem(module, config) do
    case Kind.check(module, config) do
      :ok -> nil
      {:error, message} -> message
    end
  end

  @doc "Whether boxes of this kind open into an editor of their own."
  def own?(module), do: Kind.has?(module, :editor, 1) or Kind.has?(module, :language, 0)

  defp plain(config) do
    rows =
      for {key, value} <- Enum.sort(config) do
        %{label: key, at: [key], value: value, as: if(key == "source", do: :code, else: :json)}
      end

    rows ++ [%{label: "+", at: [:new_key], value: nil, as: :json}]
  end

  @doc "A row for a value, edited as JSON."
  def row(label, at, value), do: %{label: label, at: at, value: value, as: :json}

  @doc "The config with `value` put where `at` says."
  @spec put(map, [term], term) :: map
  def put(config, at, value), do: put_at(config, at, value)

  defp put_at(_old, [], value), do: value
  defp put_at(list, [:new], value) when is_list(list), do: list ++ [value]
  defp put_at(nil, [:new], value), do: [value]

  defp put_at(list, [index | rest], value) when is_list(list) and is_integer(index) do
    List.replace_at(list, index, put_at(Enum.at(list, index), rest, value))
  end

  defp put_at(map, [key | rest], value) when is_map(map) and is_binary(key) do
    Map.put(map, key, put_at(Map.get(map, key), rest, value))
  end

  defp put_at(nil, [key | rest], value) when is_binary(key), do: %{key => put_at(nil, rest, value)}

  @doc "The config with what is at `at` taken out."
  @spec delete(map, [term]) :: map
  def delete(config, at), do: delete_at(config, at)

  defp delete_at(list, [index]) when is_list(list) and is_integer(index),
    do: List.delete_at(list, index)

  defp delete_at(map, [key]) when is_map(map), do: Map.delete(map, key)

  defp delete_at(list, [index | rest]) when is_list(list) do
    List.replace_at(list, index, delete_at(Enum.at(list, index), rest))
  end

  defp delete_at(map, [key | rest]) when is_map(map),
    do: Map.put(map, key, delete_at(Map.fetch!(map, key), rest))
end
