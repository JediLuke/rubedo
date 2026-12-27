defmodule Rubedo.Runtime.Scheduler do
  @moduledoc """
  Runs a graph one message at a time, on a clock that only moves when asked.

  In a test run the hosts send nothing to each other. Every message and
  every timer comes here. The scheduler hands out one message, waits to be
  told it has been dealt with, and hands out the next, so at any moment at
  most one box is doing anything, and the order things happen in is the
  same every time. Timers go off in order of when they are due, and time
  jumps straight to the next one: a graph that waits an hour takes no
  longer to test than one that waits a millisecond.

  Nothing happens until somebody calls `advance/2`, which runs until one of:

    * `{:quiet, now}` — nothing is waiting and no timer is set
    * `{:time, now}` — the time asked for has passed; timers remain
    * `{:budget, now}` — the number of messages allowed has been handed out
    * `{:break, at}` — the next message is for a port with a breakpoint on
      it. It has not been delivered. Advancing again delivers it.
    * `{:stepped, what}` — one message was delivered, as asked

  A box that crashes on the message it was handed is waited for: nothing
  else moves until it is back up.
  """

  use GenServer

  alias Rubedo.Runtime.Host

  def start_link({run, _expected, _replay} = arg) do
    GenServer.start_link(__MODULE__, arg, name: Host.via(run, :scheduler))
  end

  def child_spec(arg),
    do: %{id: :scheduler, start: {__MODULE__, :start_link, [arg]}, restart: :temporary}

  @doc """
  Run until something stops it. `for_ms:` is how far the clock may move,
  `budget:` how many messages may be delivered (100 000 unless said),
  `step: true` stops after one.
  """
  def advance(run, opts \\ []) do
    GenServer.call(Host.via(run, :scheduler), {:advance, opts}, Keyword.get(opts, :timeout, 60_000))
  end

  @doc "Stop before delivering to any of these `{path, port}` inputs."
  def set_breaks(run, breaks), do: GenServer.call(Host.via(run, :scheduler), {:breaks, breaks})

  @doc "The time on the run's clock, in milliseconds since it started."
  def now(run), do: GenServer.call(Host.via(run, :scheduler), :now)

  @doc "What is waiting to be delivered, in order, and the timers that are set."
  def waiting(run), do: GenServer.call(Host.via(run, :scheduler), :waiting)

  # ── state ───────────────────────────────────────────────────────────────

  @impl true
  def init({run, expected, replay}) do
    # every host of the run finds the scheduler in the run's settings
    settings = Host.settings(run)
    :ok = Registry.put_meta(Host.registry(), {:run, run}, %{settings | scheduler: self()})

    state = %{
      run: run,
      expected: expected,
      up: MapSet.new(),
      begun: false,
      # before every box is up, what they post arrives in no fixed order; it
      # is kept aside and put in order of who sent it
      early: [],
      early_timers: [],
      queue: :queue.new(),
      # {due, n, path, message}, soonest first
      timers: [],
      n: 0,
      now: 0,
      out: nil,
      waiting_for: nil,
      drive: nil,
      breaks: MapSet.new(),
      pass: nil
    }

    state =
      Enum.reduce(replay, state, fn {at, path, port, payload}, state ->
        set_timer(state, at, path, {:replay, port, payload})
      end)

    {:ok, state}
  end

  @impl true
  def handle_call({:advance, opts}, from, %{drive: nil} = state) do
    until =
      case Keyword.fetch(opts, :for_ms) do
        {:ok, ms} -> state.now + ms
        :error -> :infinity
      end

    drive = %{
      from: from,
      until: until,
      budget: Keyword.get(opts, :budget, 100_000),
      step: Keyword.get(opts, :step, false),
      stepped: nil
    }

    {:noreply, pump(%{state | drive: drive})}
  end

  def handle_call({:breaks, breaks}, _from, state) do
    {:reply, :ok, %{state | breaks: MapSet.new(breaks)}}
  end

  def handle_call(:now, _from, state), do: {:reply, state.now, state}

  def handle_call(:waiting, _from, state) do
    waiting = %{
      now: state.now,
      messages:
        for(
          {to, message} <- :queue.to_list(state.queue),
          visible?(message),
          do: describe(to, message)
        ),
      timers: for({due, _n, path, _message} <- state.timers, do: {due, path})
    }

    {:reply, waiting, state}
  end

  @impl true
  def handle_info({:post, from, to, message}, %{begun: false} = state) do
    {:noreply, %{state | early: [{from, to, message} | state.early]}}
  end

  def handle_info({:post, _from, to, message}, state) do
    {:noreply, pump(%{state | queue: :queue.in({to, message}, state.queue)})}
  end

  def handle_info({:timer, path, message, ms}, %{begun: false} = state) do
    {:noreply, %{state | early_timers: [{path, message, ms} | state.early_timers]}}
  end

  def handle_info({:timer, path, message, ms}, state) do
    {:noreply, pump(set_timer(state, state.now + ms, path, message))}
  end

  def handle_info({:up, path}, state) do
    state = %{state | up: MapSet.put(state.up, path)}
    state = if state.waiting_for == path, do: %{state | waiting_for: nil}, else: state
    {:noreply, pump(begin(state))}
  end

  def handle_info({:done, ref}, %{out: %{ref: ref, monitor: monitor}} = state) do
    Process.demonitor(monitor, [:flush])
    {:noreply, pump(%{state | out: nil})}
  end

  # the box died on the message it was handed: wait for it to come back
  def handle_info(
        {:DOWN, monitor, :process, _pid, _reason},
        %{out: %{monitor: monitor, path: path}} = state
      ) do
    {:noreply, %{state | out: nil, waiting_for: path}}
  end

  # Once every box is up, put what they said on the way up in a fixed order:
  # by who said it, and for each, in the order it was said.
  defp begin(%{begun: false, up: up, expected: expected} = state) do
    if MapSet.size(up) >= expected do
      posts = state.early |> Enum.reverse() |> Enum.sort_by(&elem(&1, 0))

      queue =
        Enum.reduce(posts, state.queue, fn {_from, to, message}, q ->
          :queue.in({to, message}, q)
        end)

      timers = state.early_timers |> Enum.reverse() |> Enum.sort_by(&elem(&1, 0))

      state = %{state | begun: true, queue: queue, early: [], early_timers: []}

      Enum.reduce(timers, state, fn {path, message, ms}, state ->
        set_timer(state, ms, path, message)
      end)
    else
      state
    end
  end

  defp begin(state), do: state

  defp set_timer(state, due, path, message) do
    timers = Enum.sort([{due, state.n, path, message} | state.timers])
    %{state | timers: timers, n: state.n + 1}
  end

  # ── handing out ─────────────────────────────────────────────────────────

  defp pump(%{drive: nil} = state), do: state
  defp pump(%{out: out} = state) when out != nil, do: state
  defp pump(%{waiting_for: path} = state) when path != nil, do: state
  defp pump(%{begun: false} = state), do: state

  defp pump(%{drive: %{stepped: what}} = state) when what != nil,
    do: finish(state, {:stepped, what})

  defp pump(%{drive: %{budget: 0}} = state), do: finish(state, {:budget, state.now})

  defp pump(%{drive: drive} = state) do
    case :queue.out(state.queue) do
      {{:value, {to, message}}, queue} ->
        if stop_here?(state, to, message) do
          finish(%{state | pass: message}, {:break, describe(to, message)})
        else
          hand(%{state | queue: queue, pass: nil}, to, message)
        end

      {:empty, _} ->
        case state.timers do
          [] ->
            finish(state, {:quiet, state.now})

          [{due, _n, _path, _message} | _] when drive.until != :infinity and due > drive.until ->
            finish(%{state | now: drive.until}, {:time, drive.until})

          [{due, _n, path, message} | timers] ->
            hand(%{state | timers: timers, now: due}, path, message)
        end
    end
  end

  defp stop_here?(%{pass: message}, _to, message), do: false

  defp stop_here?(%{breaks: breaks}, to, {:data, _key, _life, _far, port, _envelope, _payload}) do
    {to, port} in breaks
  end

  defp stop_here?(_state, _to, _message), do: false

  defp hand(state, to, message) do
    case Host.whereis(state.run, to) do
      nil ->
        # the box was taken out of the plan while this was on its way
        pump(state)

      pid ->
        ref = make_ref()
        monitor = Process.monitor(pid)
        send(pid, {:sched, ref, message})
        drive = %{state.drive | budget: state.drive.budget - 1}

        drive =
          if drive.step and visible?(message),
            do: %{drive | stepped: describe(to, message)},
            else: drive

        %{state | out: %{ref: ref, monitor: monitor, path: to}, drive: drive}
    end
  end

  defp finish(%{drive: %{from: from}} = state, result) do
    GenServer.reply(from, result)
    %{state | drive: nil}
  end

  # The messages a person would call a step: data, a timer, something from
  # outside. Credit and the talk between the two ends of a wire are not.
  defp visible?({:data, _, _, _, _, _, _}), do: true
  defp visible?({:timer, _, _}), do: true
  defp visible?({:inject, _, _}), do: true
  defp visible?({:replay, _, _}), do: true
  defp visible?(_), do: false

  defp describe(to, {:data, {from, _}, _life, _far, port, envelope, payload}) do
    %{what: :message, path: to, port: port, from: from, payload: payload, envelope: envelope}
  end

  defp describe(to, {:timer, _life, name}), do: %{what: :timer, path: to, name: name}

  defp describe(to, {:inject, port, payload}),
    do: %{what: :inject, path: to, port: port, payload: payload}

  defp describe(to, {:replay, port, payload}),
    do: %{what: :replay, path: to, port: port, payload: payload}
end
