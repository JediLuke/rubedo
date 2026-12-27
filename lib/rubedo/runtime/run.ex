defmodule Rubedo.Runtime.Run do
  @moduledoc """
  A plan, running.

  Each box of the plan gets a host process, and all the hosts of a run sit
  under one supervisor. A host that crashes is started again; its
  neighbours carry on. When hosts crash faster than `max_restarts` in
  `max_seconds`, the supervisor gives up and the whole run stops.

  A run is started `:live` (the usual way: every box its own process,
  running as fast as it can, on the real clock) or `:test` (one message at a
  time, on a clock that moves when told to; see `Rubedo.Runtime.Scheduler`).
  """

  alias Rubedo.Core.Plan
  alias Rubedo.Runtime.{Events, Host, Recorder, Scheduler}

  @runs Rubedo.Runtime.Runs

  @type t :: pos_integer

  @doc """
  Start `plan`. Returns the run's number.

    * `watch: true` — the calling process watches the run from before its
      first message (see `Rubedo.Runtime.Events`)
    * `mode: :test` — run under a scheduler
    * `journal: path` — write every event to a file
    * `mute: [path]` and `replay: [{at_ms, path, port, payload}]` — for
      playing a recording again (test mode): muted boxes say nothing for
      themselves, and the recorded messages are put on their ports
    * `fuse: true` — run each run of pure boxes as one (`Rubedo.Core.Fuse`)
    * `place: %{path => node}` — run those boxes on other machines
    * `max_restarts:`, `max_seconds:` — when the supervisor gives up
  """
  @spec start(Plan.t(), keyword) :: {:ok, t}
  def start(%Plan{} = plan, opts \\ []) do
    fuse? = Keyword.get(opts, :fuse, false)
    %Plan{instances: instances} = plan = fused(plan, fuse?)
    run = System.unique_integer([:positive, :monotonic])
    test? = Keyword.get(opts, :mode, :live) == :test
    place = Keyword.get(opts, :place, %{})
    false = test? and place != %{}

    settings = %{
      plan: plan,
      scheduler: nil,
      origin: node(),
      fuse: fuse?,
      mute: MapSet.new(Keyword.get(opts, :mute, [])),
      distributed: place != %{},
      place: place,
      limits: Keyword.take(opts, [:max_restarts, :max_seconds])
    }

    if Keyword.get(opts, :watch, false), do: Events.watch(run)

    here = for path <- Enum.sort(Map.keys(instances)), not is_map_key(place, path), do: path

    scheduler =
      if test?,
        do: [{Scheduler, {run, map_size(instances), Keyword.get(opts, :replay, [])}}],
        else: []

    recorder = [{Recorder, {run, Keyword.take(opts, [:journal])}}]
    :ok = start_part(run, settings, here, recorder ++ scheduler)

    elsewhere = Enum.group_by(Map.keys(place), &Map.fetch!(place, &1))

    for {node, paths} <- elsewhere do
      :ok = :erpc.call(node, __MODULE__, :start_part, [run, settings, Enum.sort(paths), []])
    end

    # every host is up and waiting; from here on a host that starts does not wait
    :ok = go_part(run, here)
    for {node, paths} <- elsewhere, do: :ok = :erpc.call(node, __MODULE__, :go_part, [run, paths])
    {:ok, run}
  end

  defp fused(plan, true), do: Rubedo.Core.Fuse.plan(plan, Rubedo.Kinds.Fused)
  defp fused(plan, false), do: plan

  @doc false
  # The part of a run that lives on this machine: a supervisor and the hosts under it.
  def start_part(run, settings, paths, first) do
    :ok = Registry.put_meta(Host.registry(), {:run, run}, settings)

    options = [
      strategy: :one_for_one,
      max_restarts: Keyword.get(settings.limits, :max_restarts, 20),
      max_seconds: Keyword.get(settings.limits, :max_seconds, 5),
      name: Host.via(run, :supervisor)
    ]

    children = first ++ for(path <- paths, do: {Host, {run, path}})

    spec = %{
      id: run,
      start: {Supervisor, :start_link, [children, options]},
      type: :supervisor,
      restart: :temporary
    }

    {:ok, _supervisor} = DynamicSupervisor.start_child(@runs, spec)
    :ok
  end

  @doc false
  def go_part(run, paths) do
    :ok = Registry.put_meta(Host.registry(), {:running, run}, true)
    for path <- paths, do: send(Host.whereis(run, path), :go)
    :ok
  end

  @doc false
  def stop_part(run) do
    case Registry.lookup(Host.registry(), {run, :supervisor}) do
      [{supervisor, _}] ->
        if Process.alive?(supervisor),
          do: :ok = DynamicSupervisor.terminate_child(@runs, supervisor)

      [] ->
        :ok
    end

    Registry.delete_meta(Host.registry(), {:running, run})
    Registry.delete_meta(Host.registry(), {:run, run})
    :ok
  end

  @doc "Stop a run and everything in it, wherever it is."
  @spec stop(t) :: :ok
  def stop(run) do
    case Registry.meta(Host.registry(), {:run, run}) do
      {:ok, %{place: place}} ->
        # a machine that has gone took its part of the run with it
        for node <- place |> Map.values() |> Enum.uniq(),
            node in Node.list(),
            do: :ok = :erpc.call(node, __MODULE__, :stop_part, [run])

      :error ->
        :ok
    end

    stop_part(run)
  end

  @doc "Whether the run is still going."
  @spec alive?(t) :: boolean
  def alive?(run) do
    # the registry forgets a name a moment after its process has gone
    case Registry.lookup(Host.registry(), {run, :supervisor}) do
      [{supervisor, _}] -> Process.alive?(supervisor)
      [] -> false
    end
  end

  @doc """
  Change the plan of a run that is going, touching only what differs.

  Boxes no longer in the plan are stopped and new ones started. A box that
  is in both keeps its process and its state: it takes up its new wires,
  and if its config changed, its kind migrates the state or it begins
  again (see `Rubedo.Runtime.Host`). Returns what was done.
  """
  @spec update(t, Plan.t()) ::
          {:ok, %{added: [Plan.path()], removed: [Plan.path()], changed: [Plan.path()]}}
  def update(run, %Plan{} = plan) do
    %{plan: old, place: place, fuse: fuse?} = settings = Host.settings(run)
    true = place == %{}
    plan = fused(plan, fuse?)
    {:ok, supervisor} = supervisor(run)

    removed = Map.keys(old.instances) -- Map.keys(plan.instances)
    added = Map.keys(plan.instances) -- Map.keys(old.instances)
    kept = Map.keys(plan.instances) -- added

    changed =
      for path <- kept,
          Map.fetch!(old.instances, path) != Map.fetch!(plan.instances, path),
          do: path

    :ok = Registry.put_meta(Host.registry(), {:run, run}, %{settings | plan: plan})

    for path <- removed do
      :ok = Supervisor.terminate_child(supervisor, path)
      :ok = Supervisor.delete_child(supervisor, path)
    end

    # the boxes that stay learn their new wires before a new box speaks to them
    for path <- kept, pid = Host.whereis(run, path) do
      send(pid, :replan)
      # and have done so before this returns
      _ = :sys.get_state(pid)
    end

    for path <- Enum.sort(added),
        do: {:ok, _} = Supervisor.start_child(supervisor, {Host, {run, path}})

    {:ok, %{added: Enum.sort(added), removed: Enum.sort(removed), changed: Enum.sort(changed)}}
  end

  defp supervisor(run) do
    case Registry.lookup(Host.registry(), {run, :supervisor}) do
      [{supervisor, _}] -> {:ok, supervisor}
      [] -> :error
    end
  end

  @doc """
  Put a message into the run from outside, on an input port of the box at
  `path`. Nothing holds this back: wires are bounded, the outside is not.
  """
  @spec inject(t, Plan.path(), binary, term) :: :ok
  def inject(run, path, port, payload) when is_binary(port) do
    case Host.settings(run) do
      %{scheduler: nil} ->
        pid = Host.whereis(run, path) || raise "no box at #{inspect(path)} in run #{run}"
        send(pid, {:inject, port, payload})

      %{scheduler: scheduler} ->
        send(scheduler, {:post, :outside, path, {:inject, port, payload}})
    end

    :ok
  end

  @doc "The state the box at `path` holds."
  @spec state(t, Plan.path()) :: term
  def state(run, path), do: GenServer.call(Host.whereis(run, path), :state)

  @doc "Whether the box at `path` is blocked, and how much is waiting."
  @spec status(t, Plan.path()) :: map
  def status(run, path), do: GenServer.call(Host.whereis(run, path), :status)

  @doc "The plan the run is on now."
  def plan(run), do: Host.settings(run).plan
end
