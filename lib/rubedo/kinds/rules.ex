defmodule Rubedo.Kinds.Rules do
  @moduledoc """
  Facts in, conclusions out: a box of Datalog rules.

      {"rules": ["path(X, Y) :- edge(X, Y).",
                 "path(X, Z) :- edge(X, Y), path(Y, Z).",
                 "dead_end(X) :- node(X), not leaves(X).",
                 "leaves(X) :- edge(X, Y)."],
       "output": ["path", "dead_end"]}

  Its wires carry collections. A message on `facts` says which facts have
  joined and which have left (`{"assert": [["edge", "a", "b"]], "retract":
  []}`); what leaves on `derived` says the same of the conclusions in the
  `output` relations. A fact is a list: the relation's name, then its
  values.

  A rule is `head :- body.` Names beginning with a capital are variables.
  The body is atoms, `not` atoms, and comparisons (`X < Y`, `X != Y`),
  joined by commas. Every variable must appear in an atom of the body that
  is not negated. A relation may not depend on its own negation, round
  whatever loop; both are refused before anything runs.

  After each change the conclusions are worked out afresh from the facts
  and compared with what they were. That is slower than keeping them up to
  date piece by piece, and never wrong.

  This one kind is both a rule set and a query: a query is a rule whose
  head is what you asked for.
  """
  @behaviour Rubedo.Core.Kind

  alias Rubedo.Core.Editor
  alias Rubedo.Kinds.Rules.Datalog

  @impl true
  def ports(_config) do
    %{
      in: [%{name: "facts", type: "changes", merge: true}],
      out: [%{name: "derived", type: "changes"}]
    }
  end

  @impl true
  def check(%{"rules" => rules} = config) when is_list(rules) do
    output = Map.get(config, "output", [])

    with true <-
           (is_list(output) and Enum.all?(output, &is_binary/1)) ||
             {:error, "output is a list of relation names"},
         {:ok, program} <- Datalog.program(rules),
         nil <-
           Enum.find_value(
             output,
             &(&1 not in Datalog.heads(program) && {:error, "no rule concludes #{&1}"})
           ) do
      :ok
    end
  end

  def check(_), do: {:error, ~s|rules is {"rules": ["head(X) :- body(X)."], "output": ["head"]}|}

  @impl true
  def init(config, _context), do: {:ok, [], build(config, MapSet.new(), MapSet.new())}

  # new rules over the same facts
  @impl true
  def migrate(_old, new, %{facts: facts, shown: shown}), do: {:ok, build(new, facts, shown)}

  defp build(config, facts, shown) do
    {:ok, program} = Datalog.program(config["rules"])
    %{program: program, output: Map.get(config, "output", []), facts: facts, shown: shown}
  end

  @impl true
  def handle("facts", %{"assert" => add, "retract" => remove}, state) do
    facts = state.facts |> MapSet.union(MapSet.new(add)) |> MapSet.difference(MapSet.new(remove))
    derived = Datalog.run(state.program, facts)
    shown = MapSet.filter(derived, fn [relation | _] -> relation in state.output end)

    added = Enum.sort(MapSet.difference(shown, state.shown))
    removed = Enum.sort(MapSet.difference(state.shown, shown))
    state = %{state | facts: facts, shown: shown}

    # nothing changed, so there is nothing to say
    if added == [] and removed == [],
      do: {:ok, [], state},
      else: {:ok, [{:emit, "derived", %{"assert" => added, "retract" => removed}}], state}
  end

  @impl true
  def editor(config) do
    rules = Map.get(config, "rules", [])

    %{
      sections: [
        %{
          heading: "rules",
          rows:
            for(
              {rule, n} <- Enum.with_index(rules),
              do: %{label: "#{n + 1}", at: ["rules", n], value: rule, as: :text}
            ) ++
              [%{label: "+", at: ["rules", :new], value: "", as: :text}]
        },
        %{
          heading: "conclusions sent on",
          rows: [Editor.row("output", ["output"], Map.get(config, "output", []))]
        }
      ]
    }
  end
end

defmodule Rubedo.Kinds.Rules.Datalog do
  @moduledoc """
  Datalog with stratified negation, worked out bottom-up to a fixed point.

  A program is its rules in layers: a relation that is negated somewhere is
  finished in an earlier layer than the rule that negates it. Within a
  layer, each round joins only against what the round before found new, so
  a long chain costs its length and not its length squared.
  """

  @type fact :: [term]

  @doc "Read rules from text. Says what is wrong with the first that is."
  @spec program([binary]) :: {:ok, [[map]]} | {:error, binary}
  def program(texts) do
    rules =
      Enum.reduce_while(Enum.with_index(texts, 1), {:ok, []}, fn {text, n}, {:ok, acc} ->
        case rule(text) do
          {:ok, rule} -> {:cont, {:ok, acc ++ [rule]}}
          {:error, why} -> {:halt, {:error, "rule #{n}: #{why}"}}
        end
      end)

    with {:ok, rules} <- rules, do: layers(rules)
  end

  def heads(layers), do: for(layer <- layers, rule <- layer, uniq: true, do: rule.head.relation)

  defp rule(text) when is_binary(text) do
    text = text |> String.trim() |> String.trim_trailing(".")

    with [head, body] <- String.split(text, ":-", parts: 2),
         {:ok, %{negated: false} = head} <- literal(head),
         {:ok, body} <- literals(split(body)) do
      positive =
        for %{relation: _, negated: false, terms: terms} <- body,
            {:var, v} <- terms,
            uniq: true,
            do: v

      loose =
        Enum.find(vars(head) ++ Enum.flat_map(body, &vars/1), &(&1 not in positive))

      if loose,
        do: {:error, "#{loose} appears nowhere in the body that would give it a value"},
        else: {:ok, %{head: head, body: body}}
    else
      [_fact_only] -> {:error, "a rule is written head :- body."}
      {:ok, %{negated: true}} -> {:error, "the head of a rule cannot be negated"}
      {:error, _} = error -> error
    end
  end

  defp rule(_), do: {:error, "a rule is text"}

  defp vars(%{terms: terms}), do: for({:var, v} <- terms, do: v)
  defp vars(%{left: left, right: right}), do: for({:var, v} <- [left, right], do: v)

  # commas between literals, not the ones inside brackets
  defp split(body) do
    {parts, last, _depth} =
      body
      |> String.graphemes()
      |> Enum.reduce({[], "", 0}, fn
        "(", {parts, now, depth} -> {parts, now <> "(", depth + 1}
        ")", {parts, now, depth} -> {parts, now <> ")", depth - 1}
        ",", {parts, now, 0} -> {parts ++ [now], "", 0}
        char, {parts, now, depth} -> {parts, now <> char, depth}
      end)

    parts ++ [last]
  end

  defp literals(texts) do
    Enum.reduce_while(texts, {:ok, []}, fn text, {:ok, acc} ->
      case literal(text) do
        {:ok, literal} -> {:cont, {:ok, acc ++ [literal]}}
        error -> {:halt, error}
      end
    end)
  end

  defp literal(text) do
    text = String.trim(text)

    cond do
      match = Regex.run(~r/^not\s+(.+)$/s, text) ->
        with {:ok, %{relation: _} = atom} <- literal(Enum.at(match, 1)),
             do: {:ok, %{atom | negated: true}}

      match = Regex.run(~r/^([a-z][A-Za-z0-9_]*)\s*\((.*)\)$/s, text) ->
        [_, relation, inside] = match

        {:ok,
         %{
           relation: relation,
           negated: false,
           terms: inside |> String.split(",") |> Enum.map(&term/1)
         }}

      match = Regex.run(~r/^(.+?)\s*(<=|>=|!=|<|>|=)\s*(.+)$/s, text) ->
        [_, left, op, right] = match
        {:ok, %{op: op, left: term(left), right: term(right)}}

      true ->
        {:error, "cannot read #{inspect(text)}"}
    end
  end

  defp term(text) do
    text = String.trim(text)

    cond do
      Regex.match?(~r/^[A-Z_]/, text) -> {:var, text}
      Regex.match?(~r/^-?\d+$/, text) -> {:const, String.to_integer(text)}
      Regex.match?(~r/^-?\d+\.\d+$/, text) -> {:const, String.to_float(text)}
      Regex.match?(~r/^".*"$/s, text) -> {:const, String.slice(text, 1..-2//1)}
      true -> {:const, text}
    end
  end

  # Put each rule in a layer after every relation it negates.
  defp layers(rules) do
    relations = for rule <- rules, uniq: true, do: rule.head.relation
    start = Map.new(relations, &{&1, 0})

    case settle(rules, start, length(relations)) do
      {:ok, layer_of} ->
        {:ok,
         rules
         |> Enum.group_by(&Map.fetch!(layer_of, &1.head.relation))
         |> Enum.sort()
         |> Enum.map(&elem(&1, 1))}

      :error ->
        {:error, "a relation depends on its own negation"}
    end
  end

  defp settle(rules, layer_of, most) do
    next =
      Enum.reduce(rules, layer_of, fn %{head: head, body: body}, acc ->
        needed =
          for %{relation: relation, negated: negated} <- body, is_map_key(acc, relation) do
            acc[relation] + if(negated, do: 1, else: 0)
          end

        Map.update!(acc, head.relation, &Enum.max([&1 | needed]))
      end)

    cond do
      next == layer_of -> {:ok, layer_of}
      Enum.any?(Map.values(next), &(&1 > most)) -> :error
      true -> settle(rules, next, most)
    end
  end

  @doc "Every fact that follows from `facts` under the program: the facts themselves and all conclusions."
  @spec run([[map]], MapSet.t(fact)) :: MapSet.t(fact)
  def run(layers, facts) do
    Enum.reduce(layers, facts, fn rules, known -> fixpoint(rules, known, known) end)
  end

  # `fresh` is what the last round found. A rule can find something new only
  # by using at least one fresh fact, so each round tries that and no more.
  defp fixpoint(rules, known, fresh) do
    by_relation = index(known)
    fresh_by = index(fresh)

    found =
      for rule <- rules,
          fact <- conclusions(rule, by_relation, fresh_by),
          fact not in known,
          into: MapSet.new(),
          do: fact

    if MapSet.size(found) == 0,
      do: known,
      else: fixpoint(rules, MapSet.union(known, found), found)
  end

  defp index(facts), do: Enum.group_by(facts, &hd/1, &tl/1)

  defp conclusions(%{head: head, body: body}, known, fresh) do
    {atoms, rest} = Enum.split_with(body, &match?(%{relation: _, negated: false}, &1))

    # once with each atom in turn reading only what is fresh
    bindings =
      for pivot <- 0..(length(atoms) - 1)//1,
          binding <- join(atoms, pivot, known, fresh),
          Enum.all?(rest, &holds?(&1, binding, known)),
          uniq: true,
          do: binding

    for binding <- bindings, do: [head.relation | Enum.map(head.terms, &value(&1, binding))]
  end

  defp join(atoms, pivot, known, fresh) do
    atoms
    |> Enum.with_index()
    |> Enum.reduce([%{}], fn {%{relation: relation, terms: terms}, n}, bindings ->
      rows = Map.get(if(n == pivot, do: fresh, else: known), relation, [])

      for binding <- bindings,
          row <- rows,
          length(row) == length(terms),
          {:ok, bound} <- [unify(terms, row, binding)] do
        bound
      end
    end)
  end

  defp unify([], [], binding), do: {:ok, binding}

  defp unify([{:const, c} | terms], [value | row], binding) do
    if c == value, do: unify(terms, row, binding), else: :no
  end

  defp unify([{:var, v} | terms], [value | row], binding) do
    case binding do
      %{^v => ^value} -> unify(terms, row, binding)
      %{^v => _other} -> :no
      _ -> unify(terms, row, Map.put(binding, v, value))
    end
  end

  defp holds?(%{relation: relation, negated: true, terms: terms}, binding, known) do
    row = Enum.map(terms, &value(&1, binding))
    row not in Map.get(known, relation, [])
  end

  defp holds?(%{op: op, left: left, right: right}, binding, _known) do
    compare(op, value(left, binding), value(right, binding))
  end

  defp compare("=", a, b), do: a == b
  defp compare("!=", a, b), do: a != b
  defp compare("<", a, b), do: a < b
  defp compare(">", a, b), do: a > b
  defp compare("<=", a, b), do: a <= b
  defp compare(">=", a, b), do: a >= b

  defp value({:const, c}, _binding), do: c
  defp value({:var, v}, binding), do: Map.fetch!(binding, v)
end

defmodule Rubedo.Kinds.ToChanges do
  @moduledoc """
  Turns a stream of messages into a collection: each message joins it.

      {"relation": "reading"}

  A message `m` becomes the fact `["reading", m]`, or, when `m` is a list,
  `["reading" | m]`.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(_config), do: %{in: [%{name: "in"}], out: [%{name: "out", type: "changes"}]}

  @impl true
  def check(%{"relation" => relation}) when is_binary(relation), do: :ok
  def check(_), do: {:error, ~s|to_changes is {"relation": name}|}

  @impl true
  def init(%{"relation" => relation}, _context), do: {:ok, [], relation}

  @impl true
  def effect(_config), do: :pure

  @impl true
  def migrate(_old, %{"relation" => relation}, _state), do: {:ok, relation}

  @impl true
  def handle("in", message, relation) do
    fact = if is_list(message), do: [relation | message], else: [relation, message]
    {:ok, [{:emit, "out", %{"assert" => [fact], "retract" => []}}], relation}
  end
end

defmodule Rubedo.Kinds.Gather do
  @moduledoc """
  Keeps a collection: takes the changes to it, and each time it changes puts
  the whole of it, in order, on `out`.
  """
  @behaviour Rubedo.Core.Kind

  @impl true
  def ports(_config),
    do: %{in: [%{name: "in", type: "changes", merge: true}], out: [%{name: "out", type: "list"}]}

  @impl true
  def init(_config, _context), do: {:ok, [], MapSet.new()}

  @impl true
  def handle("in", %{"assert" => add, "retract" => remove}, set) do
    new = set |> MapSet.union(MapSet.new(add)) |> MapSet.difference(MapSet.new(remove))
    if new == set, do: {:ok, [], set}, else: {:ok, [{:emit, "out", Enum.sort(new)}], new}
  end
end
