defmodule Delivest.Gettext do
  @moduledoc "Shared translation backend for domain messages."
  use Gettext.Backend, otp_app: :delivest
end
