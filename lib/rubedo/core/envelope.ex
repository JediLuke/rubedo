defmodule Rubedo.Core.Envelope do
  @moduledoc """
  What travels beside every payload: which message this is, which message
  caused it, and which message began the whole chain.

  An id is the path of the instance that emitted the message, which life of
  that instance it was (0 until it first crashes), and a count of what it
  has emitted in that life. It needs no clock and no random number, and is
  the same on every run that does the same thing.
  """

  @enforce_keys [:id, :root, :from]
  defstruct [:id, :root, :from, parents: []]

  @type seq :: {life :: non_neg_integer, count :: non_neg_integer}
  @type id :: {path :: [binary], seq}
  @type t :: %__MODULE__{id: id, root: id, from: {[binary], binary}, parents: [id]}

  @doc "A message emitted on `port` by the instance at `path`, caused by `cause` (or by nothing)."
  @spec new([binary], binary, seq, t | nil) :: t
  def new(path, port, seq, nil) do
    id = {path, seq}
    %__MODULE__{id: id, root: id, from: {path, port}}
  end

  def new(path, port, seq, %__MODULE__{id: parent, root: root}) do
    %__MODULE__{id: {path, seq}, root: root, from: {path, port}, parents: [parent]}
  end
end
