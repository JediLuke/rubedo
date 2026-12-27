defmodule Rubedo.GUI.Window do
  @moduledoc """
  The Scenic viewport: one window with `Rubedo.GUI.RootScene` in it.
  """

  @viewport :main_viewport

  def viewport, do: @viewport

  @doc "Open the window. Does nothing when it is already open."
  def start(opts \\ []) do
    case Process.whereis(@viewport) do
      nil ->
        {:ok, _} = Scenic.ViewPort.start(config(opts))
        :ok

      _pid ->
        :ok
    end
  end

  @doc "Close the window, if one is open. Rubedo goes on without it."
  def stop do
    case Process.whereis(@viewport) do
      nil ->
        :ok

      pid ->
        {:ok, viewport} = Scenic.ViewPort.info(pid)
        Scenic.ViewPort.stop(viewport)
        :ok
    end
  end

  def config(opts \\ []) do
    title = opts[:title] || Application.get_env(:rubedo, :window_title, "Rubedo")
    size = opts[:size] || Application.get_env(:rubedo, :window_size, {1280, 800})

    [
      name: @viewport,
      size: size,
      default_scene: {Rubedo.GUI.RootScene, []},
      drivers: [
        [
          name: :scenic_driver,
          module: Scenic.Driver.Local,
          window: [title: title, resizeable: true],
          on_close: :stop_system
        ]
      ]
    ]
  end
end
