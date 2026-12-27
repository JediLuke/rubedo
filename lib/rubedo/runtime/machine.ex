defmodule Rubedo.Runtime.Machine do
  @moduledoc """
  Another Erlang machine for boxes to run on.

  A run can put some of its boxes, or all of them, on other machines
  (`Rubedo.Runtime.Run.start/2` with `place:`). Any machine that this one
  is connected to and that has Rubedo started on it will do. This module
  starts one on the same computer, as a child of the calling process: a
  second machine with its own memory and its own schedulers, which can be
  killed without this one noticing more than the loss of the boxes on it.

  Putting the whole of a graph on a machine of its own (`everything/2`)
  keeps whatever the graph's code does to its machine away from the tool.

  This machine must itself be reachable (started with a name), or there is
  nothing for the other to talk to.
  """

  alias Rubedo.Core.Plan

  @type t :: %{peer: pid, node: node}

  @doc "Start a machine with Rubedo on it, and no window."
  @spec start() :: {:ok, t}
  def start do
    true = Node.alive?()

    # on the same computer, named the way this machine is
    [_name, host] = String.split(Atom.to_string(node()), "@")

    {:ok, peer, node} =
      :peer.start_link(%{
        name: :peer.random_name(~c"rubedo"),
        host: String.to_charlist(host),
        longnames: :net_kernel.longnames(),
        args: [~c"-setcookie", Atom.to_charlist(Node.get_cookie())]
      })

    :ok = :erpc.call(node, :code, :add_paths, [:code.get_path()])

    for {key, value} <- Application.get_all_env(:rubedo),
        do: :ok = :erpc.call(node, Application, :put_env, [:rubedo, key, value])

    :ok = :erpc.call(node, Application, :put_env, [:rubedo, :window, false])
    :ok = :erpc.call(node, Application, :put_env, [:logger, :level, Logger.level()])
    {:ok, _started} = :erpc.call(node, Application, :ensure_all_started, [:rubedo])
    # boxes on different machines find each other by names every machine knows:
    # do not hand the machine over until it knows the names there already are
    :ok = :global.sync()
    :ok = :erpc.call(node, :global, :sync, [])
    {:ok, %{peer: peer, node: node}}
  end

  @doc "Stop a machine, and with it every box that was on it."
  @spec stop(t) :: :ok
  def stop(%{peer: peer}), do: :peer.stop(peer)

  @doc "A placement that puts every box of `plan` on `node`."
  @spec everything(Plan.t(), node) :: %{Plan.path() => node}
  def everything(%Plan{instances: instances}, node), do: Map.new(Map.keys(instances), &{&1, node})
end
