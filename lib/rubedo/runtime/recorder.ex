defmodule Rubedo.Runtime.Recorder do
  @moduledoc """
  Remembers what a run did.

  One recorder watches each run and keeps, within limits:

    * for every output port, the last few messages it emitted
    * every crash: which box, why, and the message it had in hand
    * the events themselves, newest last, for the questions the debugger
      asks (`Rubedo.Core.Trace`) and for playing a run again

  With `journal: path` every event is also written to that file as it
  happens, so a run can be read back after the machine has stopped
  (`Rubedo.Runtime.Journal`).
  """

  use GenServer

  alias Rubedo.Runtime.{Events, Host, Journal}

  @ring 32
  @crashes 100
  @events 50_000

  def start_link({run, _opts} = arg),
    do: GenServer.start_link(__MODULE__, arg, name: Host.via(run, :recorder))

  def child_spec(arg),
    do: %{id: :recorder, start: {__MODULE__, :start_link, [arg]}, restart: :permanent}

  @doc "The last messages emitted on an output port, oldest first."
  def history(run, path, port),
    do: GenServer.call(Host.via(run, :recorder), {:history, {path, port}})

  @doc "The crashes so far, oldest first: `%{path:, reason:, in_hand:, at:}`."
  def crashes(run), do: GenServer.call(Host.via(run, :recorder), :crashes)

  @doc "The events so far as `{ms_since_start, event}`, oldest first."
  def events(run), do: GenServer.call(Host.via(run, :recorder), :events)

  @impl true
  def init({run, opts}) do
    Events.watch(run)

    journal =
      case Keyword.fetch(opts, :journal) do
        {:ok, path} -> Journal.open(path)
        :error -> nil
      end

    {:ok,
     %{
       run: run,
       began: System.monotonic_time(:millisecond),
       rings: %{},
       crashes: :queue.new(),
       events: :queue.new(),
       count: 0,
       journal: journal
     }}
  end

  @impl true
  def handle_info({:rubedo, run, event}, %{run: run} = state) do
    at = System.monotonic_time(:millisecond) - state.began
    if state.journal, do: Journal.write(state.journal, {at, event})

    state =
      state
      |> keep(event, at)
      |> Map.update!(:events, &:queue.in({at, event}, &1))
      |> Map.update!(:count, &(&1 + 1))

    {:noreply, trim(state)}
  end

  defp keep(state, {:emit, %{from: from}, payload}, _at) do
    ring = Map.get(state.rings, from, :queue.new())
    ring = :queue.in(payload, ring)
    ring = if :queue.len(ring) > @ring, do: :queue.drop(ring), else: ring
    %{state | rings: Map.put(state.rings, from, ring)}
  end

  defp keep(state, {:crashed, path, reason, in_hand}, at) do
    crashes = :queue.in(%{path: path, reason: reason, in_hand: in_hand, at: at}, state.crashes)
    crashes = if :queue.len(crashes) > @crashes, do: :queue.drop(crashes), else: crashes
    %{state | crashes: crashes}
  end

  defp keep(state, _event, _at), do: state

  defp trim(%{count: count} = state) when count > @events do
    %{state | events: :queue.drop(state.events), count: count - 1}
  end

  defp trim(state), do: state

  @impl true
  def handle_call({:history, port}, _from, state) do
    {:reply, :queue.to_list(Map.get(state.rings, port, :queue.new())), state}
  end

  def handle_call(:crashes, _from, state), do: {:reply, :queue.to_list(state.crashes), state}
  def handle_call(:events, _from, state), do: {:reply, :queue.to_list(state.events), state}

  @impl true
  def terminate(_reason, %{journal: journal}) when journal != nil, do: Journal.close(journal)
  def terminate(_reason, _state), do: :ok
end

defmodule Rubedo.Runtime.Journal do
  @moduledoc """
  A run's events in a file: each one a length and then the term, appended as
  it happens.
  """

  def open(path) do
    File.mkdir_p!(Path.dirname(path))
    File.open!(path, [:append, :binary, :raw])
  end

  def write(file, term) do
    binary = :erlang.term_to_binary(term)
    :ok = :file.write(file, [<<byte_size(binary)::32>>, binary])
  end

  def close(file), do: File.close(file)

  @doc "Every `{ms_since_start, event}` in the journal at `path`, oldest first."
  def read(path), do: path |> File.read!() |> terms([])

  defp terms(<<size::32, binary::binary-size(size), rest::binary>>, acc) do
    # written by this machine's own recorder, so the terms are its own
    terms(rest, [:erlang.binary_to_term(binary) | acc])
  end

  # a run that was killed mid-write leaves a torn record at the end
  defp terms(_torn_or_empty, acc), do: Enum.reverse(acc)
end
