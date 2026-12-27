defmodule Rubedo.Runtime.Host do
  @moduledoc """
  The process that runs one box.

  It holds the box's state, calls the box's kind for each message, and does
  what the kind answers. The kind's code is not wrapped in anything: if it
  raises, this process dies, and the run's supervisor starts another.

  ## Wires

  A wire lets through only as many messages as its capacity. The sending
  host keeps a count of credit for each wire out of it, takes one off for
  each message sent, and gets one back when the far end has finished with a
  message: handled it and passed on everything that came of it. With no
  credit left, what happens is the wire's choice. On `:block` the host
  keeps the message and takes no more input until there is room, which
  takes credit away from whatever feeds it in turn. That is how a slow box
  slows a whole chain down, with no queue anywhere growing without limit.

  Messages on one wire arrive in the order they were sent. Nothing is
  promised about the order across wires.

  ## Crashes

  A host that starts again has lost what it had: its state, and any message
  that was in its hands. Its neighbours must not be left waiting for credit
  that will never come, nor be given the same credit twice, so each host
  numbers its life and each end of a wire keeps track of which life of the
  other end it is dealing with:

    * A host that comes up tells everything that feeds it its new number.
      The feeder counts that wire as empty again.
    * Every message says which life of the far end the sender believed in
      when it sent it. The far end gives credit back only for messages that
      name its present life: the rest were sent before the feeder heard of
      the restart, and the feeder has already counted them back.
    * Credit names the life of the sender it answers. A sender in a later
      life ignores it.
    * A host that comes up asks everything it feeds for its number.

  Until a feeder has heard, the far end can be holding up to the wire's
  capacity over again. That is the most a wire ever holds.

  ## A plan that changes

  The plan is not handed to a host; it reads it from the run's settings,
  when it starts and again when told the plan has changed (`:replan`). A
  host whose wires changed takes up the new ones and keeps its state. A
  host whose config changed asks its kind to `migrate/3` the state, and
  where the kind cannot, begins a new life from nothing, in the same
  process.

  ## Under a scheduler

  In a test run nothing is sent from host to host. Every message goes to
  the run's scheduler, which hands them out one at a time and is told when
  each has been dealt with (see `Rubedo.Runtime.Scheduler`).
  """

  use GenServer

  alias Rubedo.Core.{Edge, Envelope, Kind, Plan, Type}
  alias Rubedo.Runtime.Events

  @registry Rubedo.Runtime.Hosts

  def registry, do: @registry
  def via(run, path), do: {:via, Registry, {@registry, {run, path}}}

  def child_spec({_run, path} = arg) do
    %{id: path, start: {__MODULE__, :start_link, [arg]}, restart: :permanent}
  end

  def start_link({run, path} = arg) do
    GenServer.start_link(__MODULE__, arg, name: via(run, path))
  end

  @doc "What a run was started with: its plan, its scheduler if it has one, and so on."
  def settings(run) do
    {:ok, settings} = Registry.meta(@registry, {:run, run})
    settings
  end

  @doc "The process running the box at `path`, on this machine or another, if it is up."
  def whereis(run, path) do
    case Registry.lookup(@registry, {run, path}) do
      [{pid, _}] ->
        # the registry hears of a death a moment after it happens
        if Process.alive?(pid), do: pid, else: nil

      [] ->
        # a box of this run that lives on another machine is known by a global name
        case :global.whereis_name({:rubedo, run, path}) do
          :undefined -> nil
          pid -> pid
        end
    end
  end

  # ── starting ────────────────────────────────────────────────────────────

  @impl true
  def init({run, path}) do
    settings = settings(run)
    # a box that starts again takes the name over from the one that died,
    # whether or not every machine has yet heard that it died
    if settings.distributed, do: :yes = :global.re_register_name({:rubedo, run, path}, self())

    state =
      wire(
        %{
          run: run,
          path: path,
          sched: settings.scheduler,
          origin: settings.origin,
          muted: path in settings.mute,
          module: nil,
          config: nil,
          user: nil,
          started: false,
          # this life's number, and how many lives came before it
          life: System.unique_integer([:positive, :monotonic]),
          lives: lives(run, path),
          credit: %{},
          far: %{},
          # messages waiting for room on a wire, oldest first
          pending: :queue.new(),
          # the newest message that did not fit on a wire whose overflow is `:latest`
          held: %{},
          # input put off while this box is blocked, oldest first
          inbox: :queue.new(),
          # credit to give back once what is pending has gone
          owed: [],
          seq: 0
        },
        settings.plan
      )

    {:ok, state, {:continue, :boot}}
  end

  # How many times a box at this path has started before in this run.
  defp lives(run, path) do
    key = {:lives, run, path}

    before =
      case Registry.meta(@registry, key) do
        {:ok, n} -> n
        :error -> 0
      end

    Registry.put_meta(@registry, key, before + 1)
    before
  end

  # Take from the plan what this box is and what it is wired to. Credit and
  # what is known of the far ends are kept for wires that were already there.
  defp wire(state, %Plan{} = plan) do
    %{module: module, config: config} = Map.fetch!(plan.instances, state.path)
    outs = Plan.edges_out_of(plan, state.path)
    %{in: ins, out: declared} = module.ports(config)

    %{
      state
      | module: module,
        config: config,
        credit: Map.new(outs, &{key(&1), Map.get(state.credit, key(&1), &1.capacity)}),
        far: Map.new(outs, &{key(&1), Map.get(state.far, key(&1))})
    }
    |> Map.merge(%{
      declared: MapSet.new([Kind.fail_port() | Enum.map(declared, & &1.name)]),
      types: for(port <- ins, Type.of(port) != "any", into: %{}, do: {port.name, Type.of(port)}),
      outs: Enum.group_by(outs, fn %Edge{from: {_, port}} -> port end),
      edges: Map.new(outs, &{key(&1), &1}),
      feeders:
        for(
          %Edge{from: {from, _}} = edge <- Plan.edges_into(plan, state.path),
          do: {from, key(edge)}
        )
    })
  end

  # The hosts of a run are started one after another, and a box that speaks
  # as soon as it is up would speak to boxes that are not there yet. So on
  # the first start every host waits to be told the whole run is up. A host
  # started again later finds the run already going and does not wait.
  @impl true
  def handle_continue(:boot, state) do
    case Registry.meta(@registry, {:running, state.run}) do
      {:ok, true} -> {:noreply, start(state)}
      :error -> {:noreply, state}
    end
  end

  defp start(%{module: module, config: config, path: path} = state) do
    {:ok, actions, user} = module.init(config, %{path: path})
    publish(state, {:started, path})
    announce(state, state.feeders, Map.keys(state.edges))
    state = %{state | user: user, started: true}

    # a box muted for a replay is told what to say; it does not speak for itself
    state = if state.muted, do: state, else: act(state, actions, nil)
    state = settle(state)
    if state.sched, do: send(state.sched, {:up, path})
    state
  end

  # Tell what feeds this box which life this is, and ask the same of what it feeds.
  defp announce(state, feeders, keys) do
    for {from, key} <- feeders, do: post(state, from, {:edge_reset, key, state.life})
    for {_, {to, _}} = key <- keys, do: post(state, to, {:edge_who, key})
  end

  # ── messages ────────────────────────────────────────────────────────────

  @impl true
  # handed out by the scheduler, which waits to hear it has been dealt with
  def handle_info({:sched, ref, message}, state) do
    {:noreply, state} = handle_info(message, state)
    send(state.sched, {:done, ref})
    {:noreply, state}
  end

  def handle_info(:go, %{started: false} = state), do: {:noreply, start(state)}
  # a host started again after the run was already going has not waited for this
  def handle_info(:go, state), do: {:noreply, state}

  def handle_info({:data, _key, _life, _believed, _port, _envelope, _payload} = input, state) do
    {:noreply, input(state, input)}
  end

  def handle_info({:inject, _port, _payload} = input, state), do: {:noreply, input(state, input)}

  def handle_info({:timer, life, name}, %{life: life, muted: false} = state) do
    {:noreply, input(state, {:timer, name})}
  end

  # set in an earlier life, or by a box that has since been muted
  def handle_info({:timer, _life, _name}, state), do: {:noreply, state}

  # a replay puts a recorded message on one of this box's output ports
  def handle_info({:replay, port, payload}, state) do
    {:noreply, state |> emit(port, payload, nil) |> settle()}
  end

  def handle_info({:credit, key, life}, %{life: life, edges: edges} = state)
      when is_map_key(edges, key) do
    %Edge{capacity: capacity} = Map.fetch!(edges, key)
    credit = Map.update!(state.credit, key, &(&1 + 1))
    true = Map.fetch!(credit, key) <= capacity
    {:noreply, %{state | credit: credit} |> flush() |> settle()}
  end

  # credit for a message sent in an earlier life, or along a wire since removed
  def handle_info({:credit, _key, _life}, state), do: {:noreply, state}

  # The box at the far end is in a new life, or this is the first we have
  # heard of the one it is in. Either way nothing sent to it so far will be
  # credited, so the wire counts as empty.
  #
  # A life is announced more than once (when the box comes up, and again in
  # answer to each feeder that asks). Only the first hearing counts: by the
  # second, messages may have gone out that will be credited.
  def handle_info({:edge_reset, key, far}, %{edges: edges} = state) when is_map_key(edges, key) do
    case state do
      %{far: %{^key => ^far}} ->
        {:noreply, state}

      _ ->
        %Edge{capacity: capacity} = Map.fetch!(edges, key)

        state = %{
          state
          | credit: Map.put(state.credit, key, capacity),
            far: Map.put(state.far, key, far)
        }

        {:noreply, state |> flush() |> settle()}
    end
  end

  # about a wire this box no longer has
  def handle_info({:edge_reset, _key, _far}, state), do: {:noreply, state}

  # a feeder that has just come up asks which life this is
  def handle_info({:edge_who, {{from, _}, _} = key}, %{started: true} = state) do
    post(state, from, {:edge_reset, key, state.life})
    {:noreply, state}
  end

  # not up yet: every feeder is told when it is
  def handle_info({:edge_who, _key}, state), do: {:noreply, state}

  def handle_info(:replan, state), do: {:noreply, replan(state)}

  @impl true
  def handle_call(:state, _from, state), do: {:reply, state.user, state}

  def handle_call(:status, _from, state) do
    status = %{
      blocked: blocked?(state),
      waiting: :queue.len(state.inbox),
      credit: state.credit
    }

    {:reply, status, state}
  end

  # A kind that raised: say what it was doing. The supervisor does the rest.
  @impl true
  def terminate(:normal, _state), do: :ok
  def terminate(:shutdown, _state), do: :ok
  def terminate({:shutdown, _}, _state), do: :ok

  def terminate(reason, state) do
    publish(state, {:crashed, state.path, describe(reason), Process.get(:rubedo_in_hand)})
  end

  defp describe({%{__exception__: true} = exception, _stack}), do: Exception.message(exception)
  defp describe({reason, [_ | _]}), do: Exception.format_banner(:error, reason)
  defp describe(reason), do: inspect(reason)

  # ── a changed plan ──────────────────────────────────────────────────────

  defp replan(state) do
    %{module: module, config: config, feeders: feeders, edges: edges} = state
    state = wire(state, settings(state.run).plan)
    new_feeders = state.feeders -- feeders
    new_keys = Map.keys(state.edges) -- Map.keys(edges)

    # what was waiting for a wire that is gone has nowhere to go
    here? = fn {edge, _envelope, _payload} -> is_map_key(state.edges, key(edge)) end

    state = %{
      state
      | pending: :queue.filter(here?, state.pending),
        held: Map.take(state.held, Map.keys(state.edges))
    }

    cond do
      not state.started ->
        state

      state.module != module ->
        begin_again(state)

      state.config != config and Kind.has?(module, :migrate, 3) ->
        {:ok, user} = module.migrate(config, state.config, state.user)
        announce(state, new_feeders, new_keys)
        %{state | user: user} |> flush() |> settle()

      state.config != config ->
        begin_again(state)

      true ->
        announce(state, new_feeders, new_keys)
        state |> flush() |> settle()
    end
  end

  # A new life in the same process: nothing remembered, every wire empty.
  defp begin_again(state) do
    start(%{
      state
      | life: System.unique_integer([:positive, :monotonic]),
        lives: lives(state.run, state.path),
        seq: 0,
        credit: Map.new(state.edges, fn {key, edge} -> {key, edge.capacity} end),
        far: Map.new(state.edges, fn {key, _} -> {key, nil} end),
        pending: :queue.new(),
        held: %{},
        owed: []
    })
  end

  # ── taking input ────────────────────────────────────────────────────────

  # Input is taken at once unless the box is blocked, or has not started.
  defp input(state, input) do
    if state.started and not blocked?(state) do
      state |> take(input) |> settle()
    else
      %{state | inbox: :queue.in(input, state.inbox)}
    end
  end

  defp blocked?(state), do: not :queue.is_empty(state.pending)

  defp take(state, {:data, key, life, believed, port, envelope, payload} = input) do
    Process.put(:rubedo_in_hand, input)
    publish(state, {:deliver, state.path, port, envelope, payload})
    fits!(state, port, payload)
    state = handled(state, state.module.handle(port, payload, state.user), envelope, port, payload)

    # a message sent before its sender heard of this life has been counted back already
    if believed == state.life, do: %{state | owed: [{key, life} | state.owed]}, else: state
  end

  defp take(state, {:inject, port, payload} = input) do
    Process.put(:rubedo_in_hand, input)
    publish(state, {:deliver, state.path, port, nil, payload})
    fits!(state, port, payload)
    handled(state, state.module.handle(port, payload, state.user), nil, port, payload)
  end

  defp take(state, {:timer, name} = input) do
    Process.put(:rubedo_in_hand, input)
    handled(state, state.module.handle_timer(name, state.user), nil, nil, nil)
  end

  # A typed input port takes only what it says it takes. Nothing is converted.
  defp fits!(%{types: types} = state, port, payload) when is_map_key(types, port) do
    type = Map.fetch!(types, port)

    if not Type.fits?(payload, type) do
      raise "#{Enum.join(state.path, "/")} takes #{type} on #{port} and was sent #{inspect(payload, limit: 5)}"
    end
  end

  defp fits!(_state, _port, _payload), do: :ok

  # The two answers a kind may give. There is no third clause: any other
  # answer is a crash.
  defp handled(state, {:ok, actions, user}, cause, _port, _payload) when is_list(actions) do
    act(%{state | user: user}, actions, cause)
  end

  defp handled(state, {:fail, reason, user}, cause, port, payload) do
    state = %{state | user: user}

    if not is_map_key(state.outs, Kind.fail_port()) do
      raise "#{Enum.join(state.path, "/")} failed (#{inspect(reason)}) and nothing is wired to its fail port"
    end

    publish(state, {:fail, state.path, reason})
    failure = %{"reason" => reason, "port" => port, "payload" => payload}
    emit(state, Kind.fail_port(), failure, cause)
  end

  defp act(state, actions, cause) do
    Enum.reduce(actions, state, fn
      {:emit, port, payload}, state when is_binary(port) ->
        emit(state, port, payload, cause)

      {:timer, name, ms}, state when is_integer(ms) and ms >= 0 ->
        timer(state, {:timer, state.life, name}, ms)
        state
    end)
  end

  defp timer(%{sched: nil}, message, ms), do: Process.send_after(self(), message, ms)
  defp timer(%{sched: sched, path: path}, message, ms), do: send(sched, {:timer, path, message, ms})

  # ── sending ─────────────────────────────────────────────────────────────

  defp emit(%{declared: declared} = state, port, payload, cause) do
    if port not in declared do
      raise "#{Enum.join(state.path, "/")} emitted on #{inspect(port)}, which is not one of its output ports"
    end

    envelope = Envelope.new(state.path, port, {state.lives, state.seq}, cause)
    publish(state, {:emit, envelope, payload})
    state = %{state | seq: state.seq + 1}

    # a port with no wire on it is a port nobody is listening to
    wires = Map.get(state.outs, port, [])
    Enum.reduce(wires, state, &offer(&2, &1, envelope, payload))
  end

  # Put a message on a wire, if the wire has room.
  defp offer(state, %Edge{overflow: overflow} = edge, envelope, payload) do
    key = key(edge)

    case {Map.fetch!(state.credit, key), overflow} do
      {credit, _} when credit > 0 ->
        deliver(state, edge, envelope, payload)

      {0, :block} ->
        if not blocked?(state), do: publish(state, {:blocked, state.path})
        %{state | pending: :queue.in({edge, envelope, payload}, state.pending)}

      {0, :drop} ->
        publish(state, {:dropped, key, envelope})
        state

      {0, :latest} ->
        with %{^key => {_edge, stale, _payload}} <- state.held do
          publish(state, {:dropped, key, stale})
        end

        %{state | held: Map.put(state.held, key, {edge, envelope, payload})}

      {0, :crash} ->
        raise "the wire #{inspect(key)} is full and its overflow is to crash"
    end
  end

  defp deliver(state, %Edge{to: {to, port}} = edge, envelope, payload) do
    key = key(edge)
    message = {:data, key, state.life, Map.fetch!(state.far, key), port, envelope, payload}

    if post(state, to, message) do
      %{state | credit: Map.update!(state.credit, key, &(&1 - 1))}
    else
      # The box at the far end is down. When it comes back it starts with
      # nothing, so this message is gone, and no credit is spent on it.
      publish(state, {:lost, key, envelope})
      state
    end
  end

  # Send whatever is waiting and now has room, keeping the rest in order.
  defp flush(state) do
    state =
      Enum.reduce(state.held, state, fn {key, {edge, envelope, payload}}, state ->
        if Map.fetch!(state.credit, key) > 0 do
          deliver(%{state | held: Map.delete(state.held, key)}, edge, envelope, payload)
        else
          state
        end
      end)

    Enum.reduce(:queue.to_list(state.pending), %{state | pending: :queue.new()}, fn
      {edge, envelope, payload} = waiting, state ->
        if Map.fetch!(state.credit, key(edge)) > 0 do
          deliver(state, edge, envelope, payload)
        else
          %{state | pending: :queue.in(waiting, state.pending)}
        end
    end)
  end

  # Once nothing is pending, the messages this box has taken are finished
  # with: give their credit back, and take up the input that was put off.
  defp settle(state) do
    cond do
      blocked?(state) ->
        state

      state.owed != [] ->
        for {{{from, _}, _} = key, life} <- state.owed, do: post(state, from, {:credit, key, life})
        settle(%{state | owed: []})

      true ->
        case :queue.out(state.inbox) do
          {{:value, input}, inbox} -> %{state | inbox: inbox} |> take(input) |> settle()
          {:empty, _} -> state
        end
    end
  end

  # Send to the box at `to`. False when it is not there. Under a scheduler
  # the message is handed over to be delivered in its turn, and the
  # scheduler waits for a box that is down, so it always gets there.
  defp post(%{sched: nil} = state, to, message) do
    case whereis(state.run, to) do
      nil ->
        false

      pid ->
        send(pid, message)
        true
    end
  end

  defp post(%{sched: sched, path: path}, to, message) do
    send(sched, {:post, path, to, message})
    true
  end

  # A run that spans machines is watched from the one it was started on.
  defp publish(%{origin: origin, run: run}, event) when origin == node() do
    Events.publish(run, event)
  end

  defp publish(%{origin: origin, run: run}, event) do
    send({Events.Relay, origin}, {:relay, run, event})
  end

  defp key(%Edge{from: from, to: to}), do: {from, to}
end
