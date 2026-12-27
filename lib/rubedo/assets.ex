defmodule Rubedo.Assets do
  @moduledoc """
  Static assets compiled into the build.

  The face is IBM Plex Mono (SIL OFL, see
  assets/fonts/IBM_Plex_Mono/LICENSE.txt).
  """

  use Scenic.Assets.Static,
    otp_app: :rubedo,
    alias: [
      mono: "fonts/IBM_Plex_Mono/IBMPlexMono-Regular.ttf",
      mono_bold: "fonts/IBM_Plex_Mono/IBMPlexMono-Bold.ttf"
    ]
end
