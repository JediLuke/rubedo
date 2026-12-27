defmodule Rubedo.CrashAndRestartSpex do
  @moduledoc "A box that crashes is started again. The rest of the graph carries on."
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  defp graph(config) do
    Window.graph(
      "crashy",
      [{"tick", "inject", config}, {"fragile", "fragile", %{"crash_on" => 3}}, {"seen", "collect"}],
      [{{"tick", "out"}, {"fragile", "in"}}, {{"fragile", "out"}, {"seen", "in"}}]
    )
  end

  # the crashes are the point here, and each one is logged
  spex "Crashes", fail_on_error_logs: false do
    scenario "one crash: the box restarts and the run goes on" do
      given_ "a box that cannot survive the number 3", context do
        :ok = Window.start(graphs: [graph(%{"every_ms" => 20})], root: "crashy")
        {:ok, context}
      end

      when_ "the graph runs past 3", context do
        Window.key(:key_space)
        Window.await(fn -> Window.wire({"fragile", "out"}, {"seen", "in"}).count >= 6 end)
        {:ok, context}
      end

      then_ "the box is marked as having restarted once", context do
        Window.await(fn -> Window.box("fragile").restarts == 1 end)
        assert "restarted 1" in Window.all_text()
        {:ok, context}
      end

      and_ "its neighbours did not restart", context do
        assert Window.box("tick").restarts == 0
        assert Window.box("seen").restarts == 0
        {:ok, context}
      end

      and_ "what came before the crash arrived, the message that killed it did not", context do
        # A box that restarts has lost what was in its hands and whatever was
        # sent to it while it was down, so a message or two after the fatal
        # one may be missing as well. Nothing arrives out of order.
        seen = Enum.reverse(Rubedo.API.box_state(["seen"]).seen)
        assert Enum.take(seen, 3) == [0, 1, 2]
        refute 3 in seen
        assert seen == Enum.sort(seen)
        assert Window.status().running
        {:ok, context}
      end
    end

    scenario "a box that crashes on everything takes the run down, and the window says so" do
      given_ "a source that sends nothing but the number 3", context do
        :ok = Window.start(graphs: [graph(%{"every_ms" => 1, "payload" => 3})], root: "crashy")
        {:ok, context}
      end

      when_ "it runs", context do
        Window.key(:key_space)
        {:ok, context}
      end

      then_ "the run stops and the status line says why", context do
        Window.await(fn -> (Window.status().notice || "") =~ "crashing faster" end, 10_000)
        refute Window.status().running
        {:ok, context}
      end

      and_ "it can be run again", context do
        Window.key(:key_space)
        Window.await(fn -> Window.status().running end)
        {:ok, context}
      end
    end
  end
end
