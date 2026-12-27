defmodule Rubedo.RunSpex do
  @moduledoc "The graph runs, and what flows along the wires is shown on them."
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  spex "Running a graph" do
    scenario "space starts the run and the wires show what they carry" do
      given_ "a fresh session, stopped", context do
        :ok = Window.start()
        assert Window.wire({"tick", "out"}, {"scale", "x"}).count == 0
        {:ok, context}
      end

      when_ "space is pressed", context do
        Window.key(:key_space)
        {:ok, context}
      end

      then_ "the status line says it is running", context do
        Window.await(fn -> Window.status().running end)
        {:ok, context}
      end

      and_ "messages are counted on the wire out of the counter", context do
        Window.await(fn -> Window.wire({"tick", "out"}, {"scale", "x"}).count >= 3 end)
        {:ok, context}
      end

      and_ "the wire out of the box that is a graph carries what its inside made", context do
        # the inside computes 3n + 1
        %{value: value} =
          Window.await(fn ->
            wire = Window.wire({"scale", "y"}, {"evens", "in"})
            wire.count >= 3 and wire
          end)

        assert rem(String.to_integer(value) - 1, 3) == 0
        {:ok, context}
      end

      and_ "evens and odds have gone their separate ways", context do
        Window.await(fn -> Rubedo.API.box_state(["even"]).seen != [] end)
        assert Enum.all?(Rubedo.API.box_state(["even"]).seen, &(rem(&1, 2) == 0))
        assert Enum.all?(Rubedo.API.box_state(["odd"]).seen, &(rem(&1, 2) == 1))
        {:ok, context}
      end

      when_ "the box that is a graph is opened while it runs", context do
        Window.double_click(Window.title_of("scale"))
        {:ok, context}
      end

      then_ "the wires inside show the values on their way through", context do
        Window.await(fn -> Window.path() == "main / scale" end)

        Window.await(fn ->
          Window.wire({"x", "out"}, {"triple", "in"}).count >= 1 and
            Window.wire({"triple", "out"}, {"plus one", "in"}).count >= 1 and
            Window.wire({"plus one", "out"}, {"y", "in"}).count >= 1
        end)

        {:ok, context}
      end

      when_ "space is pressed again", context do
        Window.key(:key_space)
        {:ok, context}
      end

      then_ "the run stops", context do
        Window.await(fn -> not Window.status().running end)
        {:ok, context}
      end
    end

    scenario "a graph that cannot run says why, and does not run" do
      given_ "a graph with a loop that nothing breaks", context do
        graph =
          Window.graph(
            "ring",
            [{"start", "inject"}, {"both", "merge"}, {"add", "math", %{"op" => "add", "arg" => 1}}],
            [
              {{"start", "out"}, {"both", "in"}},
              {{"both", "out"}, {"add", "in"}},
              {{"add", "out"}, {"both", "in"}}
            ]
          )

        :ok = Window.start(graphs: [graph], root: "ring")
        {:ok, context}
      end

      when_ "space is pressed", context do
        Window.key(:key_space)
        {:ok, context}
      end

      then_ "the status line names the loop", context do
        [problem] = Window.await(fn -> (p = Window.status().problems) != [] and p end)
        assert problem =~ "add -> both -> add" or problem =~ "both -> add -> both"
        refute Window.status().running
        {:ok, context}
      end
    end
  end
end
