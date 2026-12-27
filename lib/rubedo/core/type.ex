defmodule Rubedo.Core.Type do
  @moduledoc """
  The types a port can say it carries, and what happens where two meet.

  A port with no type carries `"any"`. Joining an output to an input gets
  one of three verdicts, and there is no fourth: nothing is ever converted
  on the way.

    * `:compatible` — every message the output can send, the input takes
    * `:checked` — the output promises nothing, so each message is checked
      as it arrives, and one that does not fit crashes the box it reached
    * `:refused` — no message the output can send would fit

  `"changes"` is the type of a wire that carries a collection: each message
  is `{"assert": [...], "retract": [...]}`, the things that have joined the
  collection and the things that have left it.
  """

  @types ~w(any number text bool list map changes)

  @type t :: binary
  @type verdict :: :compatible | :checked | :refused

  def all, do: @types
  def known?(type), do: type in @types

  @spec verdict(t, t) :: verdict
  def verdict(_from, "any"), do: :compatible
  def verdict(same, same), do: :compatible
  def verdict("any", _to), do: :checked
  def verdict(_from, _to), do: :refused

  @doc "Whether a payload is of a type."
  @spec fits?(term, t) :: boolean
  def fits?(_payload, "any"), do: true
  def fits?(payload, "number"), do: is_number(payload)
  def fits?(payload, "text"), do: is_binary(payload)
  def fits?(payload, "bool"), do: is_boolean(payload)
  def fits?(payload, "list"), do: is_list(payload)
  def fits?(payload, "map"), do: is_map(payload)

  # A change to a collection: what joins it and what leaves it. A wire that
  # carries these carries a set that changes, not a stream of messages.
  def fits?(%{"assert" => add, "retract" => remove}, "changes"),
    do: is_list(add) and is_list(remove)

  def fits?(_payload, "changes"), do: false

  @doc "The type a port spec declares."
  def of(%{type: type}), do: type
  def of(%{}), do: "any"
end
