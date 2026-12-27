defmodule Rubedo.Runtime.Events do
  @moduledoc """
  What happens in a run, told to whoever is watching it.

  Every host says here what it does: a message emitted, a message taken, a
  message dropped. The window's live values, the recorder and the tests read
  this; the boxes themselves never do.

  A watcher is sent `{:rubedo, run, event}`, where `event` is one of:

    * `{:started, path}` — the box is up (again, after a crash)
    * `{:emit, envelope, payload}` — a box put a message on an output port
    * `{:deliver, path, port, envelope, payload}` — a box took a message
    * `{:fail, path, reason}` — a box sent a message out of its `fail` port
    * `{:blocked, path}` — a box stopped taking input: a wire out of it is full
    * `{:dropped, edge, envelope}` — a full wire threw a message away
    * `{:lost, edge, envelope}` — the box at the far end was not there
    * `{:crashed, path, reason, in_hand}` — a box died, and what it was doing
  """

  @registry Rubedo.Runtime.Watchers

  def registry, do: @registry

  @doc "Send this process the events of `run`."
  def watch(run) do
    {:ok, _} = Registry.register(@registry, run, nil)
    :ok
  end

  def unwatch(run), do: Registry.unregister(@registry, run)

  @doc false
  def publish(run, event) do
    Registry.dispatch(@registry, run, fn watchers ->
      for {pid, _} <- watchers, do: send(pid, {:rubedo, run, event})
    end)
  end
end

defmodule Rubedo.Runtime.Events.Relay do
  @moduledoc """
  Takes in the events of boxes that run on other machines.

  A run is watched on the machine it was started from. A host elsewhere
  sends what it does to this process there, one process per sender, so the
  events of one box arrive in the order they happened.
  """
  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil), do: {:ok, nil}

  @impl true
  def handle_info({:relay, run, event}, state) do
    Rubedo.Runtime.Events.publish(run, event)
    {:noreply, state}
  end
end
