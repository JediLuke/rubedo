defmodule Rubedo.Core.Diagnostic do
  @moduledoc """
  One thing wrong with a graph somebody made, said in a way they can act on.

  A pass returns these for what a person got wrong. What the tool got wrong
  is not a diagnostic; it is a crash.
  """

  @enforce_keys [:code, :message]
  defstruct [:code, :message, :at]

  @type t :: %__MODULE__{code: atom, message: binary, at: term}

  def new(code, message, at \\ nil), do: %__MODULE__{code: code, message: message, at: at}
end
