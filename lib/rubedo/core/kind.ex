defmodule Rubedo.Core.Kind do
  @moduledoc """
  What a kind of node has to say for itself.

  A kind is a module. Its ports are a pure function of the node's config, so
  the same module can stand for nodes of different shapes. At run time one
  host process holds the node's state and calls `init/2` once and `handle/3`
  for each message; the kind never sends anything itself. It answers with
  one of two shapes, and the host accepts no other:

    * `{:ok, actions, state}` — carry on, having done `actions`
    * `{:fail, reason, state}` — this message could not be handled, for a
      reason the node expects to meet. It leaves on the node's `"fail"`
      port. With no wire on that port the node crashes.

  Anything unexpected is not a `:fail`. It is a crash, and the supervisor
  deals with it.

  Port names are binaries, because people make ports at run time and atoms
  made from what people type are never given back.
  """

  @type config :: %{optional(binary) => term}
  @type port_name :: binary
  @type state :: term

  @typedoc """
  `merge: true` lets more than one wire end on an input. `type` says what
  the port carries (see `Rubedo.Core.Type`); with none it carries anything.
  """
  @type port_spec :: %{
          required(:name) => port_name,
          optional(:merge) => boolean,
          optional(:type) => binary
        }

  @type ports :: %{in: [port_spec], out: [port_spec]}

  @typedoc """
  Something for the host to do: put a payload on an output port, or call
  `handle_timer/2` with `name` after `ms` milliseconds.
  """
  @type action :: {:emit, port_name, term} | {:timer, term, non_neg_integer}

  @type result :: {:ok, [action], state} | {:fail, term, state}

  @typedoc "What the host tells a node about where it is."
  @type context :: %{path: [binary]}

  @callback ports(config) :: ports
  @callback init(config, context) :: {:ok, [action], state}
  @doc "A message has arrived on an input port."
  @callback handle(port_name, payload :: term, state) :: result

  @doc "A timer set with a `{:timer, name, ms}` action has gone off."
  @callback handle_timer(name :: term, state) :: result

  @doc """
  Whether a loop may pass through this node. A loop with no breaker on it
  has no first message and no bound, so a plan with one is refused.
  """
  @callback breaker?(config) :: boolean

  @doc "Say what is wrong with a config, before anything runs."
  @callback check(config) :: :ok | {:error, binary}

  @doc """
  What running this node touches: `:pure` (its output depends only on the
  message in hand), `:stateful` (it remembers), or `:io` (it reaches outside
  the graph). A kind that does not say is taken to be `:stateful`. Only
  `:pure` nodes may be fused with their neighbours.
  """
  @callback effect(config) :: :pure | :stateful | :io

  @doc """
  The node's config was changed while it was running. Answer with the state
  to carry on with. A kind without this starts again from nothing when its
  config changes.
  """
  @callback migrate(old :: config, new :: config, state) :: {:ok, state}

  @doc """
  For kinds that judge what they saw: when a test has run, whether this
  node is satisfied.
  """
  @callback verdict(state) :: :ok | {:error, binary}

  @doc """
  For kinds with an editor of their own: what the editor shows. See
  `Rubedo.Core.Editor`.
  """
  @callback editor(config) :: map

  @doc """
  For kinds whose config holds a program, as text under `source`: the name
  of the language it is written in. A box of such a kind opens onto its
  source.
  """
  @callback language() :: binary

  @optional_callbacks handle: 3,
                      handle_timer: 2,
                      breaker?: 1,
                      check: 1,
                      effect: 1,
                      migrate: 3,
                      verdict: 1,
                      editor: 1,
                      language: 0

  @doc "The name of the port a declared failure leaves on."
  def fail_port, do: "fail"

  @doc "Whether loops may pass through a node of this kind."
  @spec breaker?(module, config) :: boolean
  def breaker?(module, config) do
    Code.ensure_loaded!(module)
    function_exported?(module, :breaker?, 1) and module.breaker?(config)
  end

  @doc "What running a node of this kind touches."
  @spec effect(module, config) :: :pure | :stateful | :io
  def effect(module, config) do
    Code.ensure_loaded!(module)
    if function_exported?(module, :effect, 1), do: module.effect(config), else: :stateful
  end

  @doc "Whether the kind has `function/arity`."
  def has?(module, function, arity) do
    Code.ensure_loaded!(module)
    function_exported?(module, function, arity)
  end

  @doc "What the kind says is wrong with `config`."
  @spec check(module, config) :: :ok | {:error, binary}
  def check(module, config) do
    Code.ensure_loaded!(module)
    if function_exported?(module, :check, 1), do: module.check(config), else: :ok
  end
end
