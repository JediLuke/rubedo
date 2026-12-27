defmodule Rubedo.BackPressureSpex do
  @moduledoc "A slow box holds back a fast one. Nothing piles up and nothing is lost."
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  spex "Back-pressure" do
    scenario "a fast source feeding a slow box is held to the wire's capacity" do
      given_ "a counter every millisecond feeding a box that takes 40", context do
        graph =
          Window.graph(
            "slow",
            [
              {"tick", "inject", %{"every_ms" => 1}},
              {"slow", "sleep", %{"ms" => 40}},
              {"seen", "collect"}
            ],
            [
              {{"tick", "out"}, {"slow", "in"}, capacity: 4},
              {{"slow", "out"}, {"seen", "in"}}
            ]
          )

        :ok = Window.start(graphs: [graph], root: "slow")
        {:ok, context}
      end

      when_ "it runs for a while", context do
        Window.key(:key_space)
        Window.await(fn -> Window.wire({"slow", "out"}, {"seen", "in"}).count >= 8 end)
        {:ok, context}
      end

      then_ "the source is never more than the wire's capacity ahead", context do
        sent = Window.wire({"tick", "out"}, {"slow", "in"}).count
        done = Window.wire({"slow", "out"}, {"seen", "in"}).count
        # 4 on the wire, 1 in the slow box's hands, and the two counts are
        # read a moment apart
        assert sent - done <= 4 + 1 + 2
        {:ok, context}
      end

      and_ "everything that arrived is in order with nothing missing", context do
        seen = Enum.reverse(Rubedo.API.box_state(["seen"]).seen)
        assert seen == Enum.to_list(0..(length(seen) - 1))
        {:ok, context}
      end
    end
  end
end
