defmodule Rubedo.Store do
  @moduledoc """
  Graphs as files in a folder.

  Each graph is two files: `name.rubedo.json` is the program, and
  `name.layout.json` is where its boxes are drawn. Moving a box changes only
  the second, so the history of the first is the history of the program.
  Both are canonical JSON: the same graph always gives the same bytes.
  """

  alias Rubedo.Core.{Canonical, Diagnostic, Format, Graph, Layout}

  @graph ".rubedo.json"
  @layout ".layout.json"

  @doc "Write every graph, and where its boxes are, into `dir`. Files of graphs no longer there are removed."
  @spec save(Path.t(), [Graph.t()], %{binary => Layout.t()}) :: :ok
  def save(dir, graphs, layouts) do
    File.mkdir_p!(dir)
    names = MapSet.new(graphs, & &1.name)

    for file <- File.ls!(dir), String.ends_with?(file, @graph) do
      name = String.replace_suffix(file, @graph, "")

      if name not in names do
        File.rm!(Path.join(dir, file))
        File.rm(Path.join(dir, name <> @layout))
      end
    end

    for graph <- graphs do
      layout = Layout.place(graph, Map.get(layouts, graph.name, %{}))
      File.write!(Path.join(dir, graph.name <> @graph), Canonical.encode(Format.to_data(graph)))
      File.write!(Path.join(dir, graph.name <> @layout), Canonical.encode(Layout.to_data(layout)))
    end

    :ok
  end

  @doc "Read every graph in `dir`."
  @spec load(Path.t()) :: {:ok, [Graph.t()], %{binary => Layout.t()}} | {:error, [Diagnostic.t()]}
  def load(dir) do
    files = for file <- Enum.sort(File.ls!(dir)), String.ends_with?(file, @graph), do: file

    read =
      for file <- files do
        with {:ok, data} <- decode(Path.join(dir, file)),
             {:ok, graph} <- Format.from_data(data) do
          {:ok, graph, layout(dir, graph.name)}
        end
      end

    case for({:error, problems} <- read, problem <- List.wrap(problems), do: problem) do
      [] ->
        {:ok, for({:ok, graph, _} <- read, do: graph),
         for({:ok, graph, layout} <- read, into: %{}, do: {graph.name, layout})}

      problems ->
        {:error, problems}
    end
  end

  # A file somebody may have edited by hand: what is wrong with it is theirs to be told.
  defp decode(path) do
    case Jason.decode(File.read!(path)) do
      {:ok, data} ->
        {:ok, data}

      {:error, error} ->
        {:error, Diagnostic.new(:not_json, "#{Path.basename(path)}: #{Exception.message(error)}")}
    end
  end

  # A graph with no layout file, or one that does not read, is laid out afresh.
  defp layout(dir, name) do
    path = Path.join(dir, name <> @layout)

    with true <- File.exists?(path),
         {:ok, data} <- decode(path),
         {:ok, layout} <- Layout.from_data(data) do
      layout
    else
      _ -> %{}
    end
  end
end
