defmodule Rubedo.Application do
  @moduledoc """
  The supervision tree.
  """
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {Registry, keys: :unique, name: Rubedo.Runtime.Hosts},
      {Registry, keys: :duplicate, name: Rubedo.Runtime.Watchers},
      {DynamicSupervisor, name: Rubedo.Runtime.Runs, strategy: :one_for_one},
      # Scenic with no viewport: this starts Scenic.PubSub. The window, when
      # there is one, is started once the workspace is up.
      Rubedo.Runtime.Events.Relay,
      {Scenic, []},
      Rubedo.Runtime.Workspace
    ]

    with {:ok, supervisor} <-
           Supervisor.start_link(children, strategy: :one_for_one, name: Rubedo.Supervisor) do
      if Application.get_env(:rubedo, :window, true), do: Rubedo.GUI.Window.start()
      {:ok, supervisor}
    end
  end
end
