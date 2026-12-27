defmodule Rubedo.Kinds do
  @moduledoc """
  The kinds of node that come with the tool, by the name a box uses for them.
  """

  alias Rubedo.Kinds

  @kinds %{
    "input" => Kinds.Input,
    "output" => Kinds.Output,
    "inject" => Kinds.Inject,
    "math" => Kinds.Math,
    "filter" => Kinds.Filter,
    "merge" => Kinds.Merge,
    "delay" => Kinds.Delay,
    "sleep" => Kinds.Sleep,
    "collect" => Kinds.Collect,
    "elixir" => Kinds.Code,
    "erlang" => Kinds.Erlang,
    "lfe" => Kinds.Lfe,
    "gleam" => Kinds.Gleam,
    "javascript" => Kinds.JavaScript,
    "python" => Kinds.Python,
    "wasm" => Kinds.Wasm,
    "expect" => Kinds.Expect,
    "fragile" => Kinds.Fragile,
    "fuzzy" => Kinds.Fuzzy,
    "decision_table" => Kinds.DecisionTable,
    "statechart" => Kinds.Statechart,
    "sheet" => Kinds.Sheet,
    "rules" => Kinds.Rules,
    "to_changes" => Kinds.ToChanges,
    "gather" => Kinds.Gather
  }

  @doc """
  Every kind of box there is: those that come with the tool, and any the
  application's config adds under `config :rubedo, kinds: %{"name" => Module}`.
  """
  @spec all() :: %{binary => module}
  def all, do: Map.merge(@kinds, Application.get_env(:rubedo, :kinds, %{}))

  @doc "How a box of each kind is set up when it is first added."
  @spec defaults() :: %{binary => map}
  def defaults do
    %{
      "input" => %{"port" => "in"},
      "output" => %{"port" => "out"},
      "inject" => %{"every_ms" => 500},
      "math" => %{"op" => "add", "arg" => 1},
      "filter" => %{"test" => "even"},
      "merge" => %{},
      "delay" => %{"ms" => 100},
      "sleep" => %{"ms" => 100},
      "collect" => %{},
      "fragile" => %{"crash_on" => 3},
      "expect" => %{"count" => 1},
      "fuzzy" => %{
        "inputs" => %{
          "temp" => %{
            "range" => [0, 40],
            "sets" => %{"cold" => [0, 0, 20], "warm" => [10, 20, 30], "hot" => [20, 40, 40]}
          }
        },
        "output" => %{
          "name" => "fan",
          "range" => [0, 100],
          "sets" => %{"low" => [0, 0, 50], "high" => [50, 100, 100]}
        },
        "rules" => [
          %{"if" => %{"temp" => "cold"}, "then" => "low"},
          %{"if" => %{"temp" => "hot"}, "then" => "high"}
        ]
      },
      "decision_table" => %{
        "rules" => [%{"when" => %{"n" => %{"gte" => 10}}, "then" => %{"size" => "big"}}],
        "default" => %{"size" => "small"}
      },
      "statechart" => %{
        "initial" => "off",
        "transitions" => [
          %{"from" => "off", "on" => "press", "to" => "on"},
          %{"from" => "on", "on" => "press", "to" => "off"}
        ]
      },
      "sheet" => %{"inputs" => ["x"], "cells" => %{"double" => "=x * 2"}, "outputs" => ["double"]},
      "rules" => %{
        "rules" => ["path(X, Y) :- edge(X, Y).", "path(X, Z) :- edge(X, Y), path(Y, Z)."],
        "output" => ["path"]
      },
      "to_changes" => %{"relation" => "fact"},
      "erlang" => %{
        "source" => ~s|handle(<<"in">>, N, State) ->\n    {ok, [{emit, <<"out">>, N}], State}.|
      },
      "lfe" => %{
        "source" =>
          ~s|(defun handle\n  ((#"in" n state)\n   (tuple 'ok (list (tuple 'emit #"out" n)) state)))|
      },
      "gleam" => %{
        "source" =>
          ~s|pub fn handle(_port: String, n: Int, state: Nil) {\n  Ok(#([#("out", n)], state))\n}|
      },
      "javascript" => %{
        "source" => ~s|function handle(port, n, state) {\n  return {emit: [["out", n]], state};\n}|
      },
      "python" => %{
        "source" =>
          ~s|def handle(port, n, state):\n    return {"emit": [["out", n]], "state": state}|
      },
      # (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add)
      "wasm" => %{
        "module" => "AGFzbQEAAAABBwFgAn9/AX8DAgEABwcBA2FkZAAACgkBBwAgACABags=",
        "export" => "add"
      },
      "gather" => %{},
      "elixir" => %{
        "source" =>
          ~s|def handle("in", payload, state) do\n  {:ok, [{:emit, "out", payload}], state}\nend|
      }
    }
  end
end
