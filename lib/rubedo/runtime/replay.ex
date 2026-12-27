defmodule Rubedo.Runtime.Replay do
  @moduledoc """
  Plays a recorded run again.

  What a run did is a list of events, from its recorder while it lives
  (`Rubedo.Runtime.Recorder.events/1`) or from its journal afterwards
  (`Rubedo.Runtime.Journal.read/1`). The boxes that touch the world outside
  the graph (`effect: :io`: clocks, files, code in another language) are
  not run again: each is muted, and what it said in the recording is put
  on its output ports at the times it said it. Every other box runs as
  itself, on what the recording feeds it.

  The plan need not be the one that was recorded. Change a box downstream
  of the recorded ones and play the recording through the new graph, and
  you see what it would have done with the same input.

  The replay runs in test mode, on its own clock: `Rubedo.Runtime.Scheduler`
  steps it, sets breakpoints in it, and runs it to the end.
  """

  alias Rubedo.Core.{Envelope, Kind, Plan}
  alias Rubedo.Runtime.Run

  @doc """
  Start a replay of `events` through `plan`. Returns the run.

  `mute:` names the boxes to replay from the recording, when it is not to
  be every `:io` box in the plan.
  """
  @spec start(Plan.t(), [{non_neg_integer, term}], keyword) :: {:ok, Run.t()}
  def start(%Plan{} = plan, events, opts \\ []) do
    muted = Keyword.get_lazy(opts, :mute, fn -> io(plan) end)

    Run.start(
      plan,
      [mode: :test, mute: muted, replay: said(events, muted)] ++
        Keyword.take(opts, [:watch, :journal])
    )
  end

  @doc "The boxes of a plan that touch the world outside the graph."
  def io(%Plan{instances: instances}) do
    for {path, %{module: module, config: config}} <- instances,
        Kind.effect(module, config) == :io,
        do: path
  end

  @doc "What the boxes at `paths` said in a recording, as `{at_ms, path, port, payload}`."
  def said(events, paths) do
    for {at, {:emit, %Envelope{from: {path, port}}, payload}} <- events,
        path in paths,
        do: {at, path, port, payload}
  end
end
