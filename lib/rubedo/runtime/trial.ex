defmodule Rubedo.Runtime.Trial do
  @moduledoc """
  Runs a graph as a test.

  A test is a graph like any other: boxes that put messages in, the boxes
  under test, and boxes that judge what comes out (any kind with a
  `verdict/1`, such as `expect`). It is run under a scheduler, on a clock
  that jumps from one timer to the next, until nothing is left to happen,
  and then each judging box is asked what it thinks. No test sleeps.

      %{passed: false,
        outcome: {:quiet, 40},
        verdicts: [%{path: ["sees evens"], ok: false, message: "expected [2, 4], saw [2]"}],
        crashes: [],
        problems: []}
  """

  alias Rubedo.Core.{Elaborate, Kind, Library, Validate}
  alias Rubedo.Runtime.{Recorder, Run, Scheduler}

  @doc """
  Run the graph named `name` as a test, until nothing is left to happen.

  A graph that never goes quiet (a source with no end) fails, unless
  `for_ms:` says how long, on the run's own clock, it is to be given.
  """
  @spec run(Library.t(), binary, keyword) :: map
  def run(%Library{} = library, name, opts \\ []) do
    with {:ok, plan} <- Elaborate.plan(library, name),
         :ok <- Validate.plan(plan) do
      {:ok, run} = Run.start(plan, mode: :test, max_restarts: 3)
      outcome = Scheduler.advance(run, Keyword.take(opts, [:for_ms]))

      verdicts =
        for {path, %{module: module}} <- Enum.sort(plan.instances),
            Kind.has?(module, :verdict, 1) do
          case module.verdict(Run.state(run, path)) do
            :ok -> %{path: path, ok: true, message: nil}
            {:error, message} -> %{path: path, ok: false, message: message}
          end
        end

      crashes = Recorder.crashes(run)
      :ok = Run.stop(run)

      %{
        # a run cut short by the limit on messages never went quiet, and was not told how long to go on
        passed:
          Enum.all?(verdicts, & &1.ok) and crashes == [] and elem(outcome, 0) in [:quiet, :time],
        outcome: outcome,
        verdicts: verdicts,
        crashes: crashes,
        problems: []
      }
    else
      {:error, problems} ->
        %{passed: false, outcome: nil, verdicts: [], crashes: [], problems: problems}
    end
  end

  @doc "The graphs of a library that are tests: those whose name begins `test `."
  def tests(%Library{graphs: graphs}) do
    graphs |> Map.keys() |> Enum.filter(&String.starts_with?(&1, "test ")) |> Enum.sort()
  end

  @doc "Run every test in the library: `%{name => result}`."
  def run_all(%Library{} = library, opts \\ []) do
    Map.new(tests(library), &{&1, run(library, &1, opts)})
  end
end
