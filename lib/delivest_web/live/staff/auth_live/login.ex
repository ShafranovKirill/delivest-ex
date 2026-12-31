defmodule DelivestWeb.Staff.AuthLive.Login do
  use DelivestWeb, :live_view
  alias Delivest.Identity

  defmodule LoginForm do
    use Ecto.Schema
    import Ecto.Changeset
    use Gettext, backend: DelivestWeb.Gettext

    @type t :: %__MODULE__{}

    @primary_key false
    embedded_schema do
      field :login, :string
      field :password, :string
    end

    def changeset(data \\ %__MODULE__{}, attrs) do
      data
      |> cast(attrs, [:login, :password])
      |> validate_required([:login, :password], message: dgettext_noop("errors", "is required"))
      |> validate_format(:login, Identity.login_regex(),
        message: dgettext_noop("errors", "should be a login")
      )
      |> validate_format(:password, Identity.password_regex(),
        message:
          dgettext_noop(
            "errors",
            "must be at least 8 characters long and contain at least one uppercase letter, one lowercase letter, one number, and one special character"
          )
      )
    end
  end

  def mount(_params, _session, socket) do
    if socket.assigns[:current_staff] do
      {:ok, redirect(socket, to: ~p"/staff")}
    else
      changeset = LoginForm.changeset(%{})

      {:ok,
       assign(socket,
         form: to_form(changeset, as: "user"),
         error_message: nil,
         trigger_action: false
       )}
    end
  end

  def handle_event("validate", %{"user" => params}, socket) do
    changeset =
      %LoginForm{}
      |> LoginForm.changeset(params)
      |> Map.put(:action, :validate)

    {:noreply,
     socket
     |> clear_flash(:error)
     |> assign(form: to_form(changeset, as: "user"), error_message: nil)}
  end

  def handle_event("submit", %{"user" => params}, socket) do
    changeset =
      %LoginForm{}
      |> LoginForm.changeset(params)
      |> Map.put(:action, :insert)

    if changeset.valid? do
      login = Ecto.Changeset.get_field(changeset, :login)

      case Identity.get_staff_by_login(login) do
        {:ok, _account} ->
          {:noreply, assign(socket, form: to_form(changeset, as: "user"), trigger_action: true)}

        {:error, :not_found} ->
          {:noreply,
           assign(socket,
             form: to_form(changeset, as: "user"),
             error_message: gettext("Invalid login or password")
           )}
      end
    else
      {:noreply, assign(socket, form: to_form(changeset, as: "user"))}
    end
  end

  def render(assigns) do
    assigns = assign(assigns, :current_locale, Gettext.get_locale(DelivestWeb.Gettext))

    ~H"""
    <div class="staff-auth relative grid min-h-dvh place-items-center px-4 pb-8 pt-20">
      <div class="absolute right-4 top-4 flex items-center gap-2">
        <.button
          :if={@current_locale == "ru"}
          variant="outline"
          href={~p"/locale/en"}
          lang="en"
          aria-label="English"
        >EN</.button>
        <.button
          :if={@current_locale != "ru"}
          variant="outline"
          href={~p"/locale/ru"}
          lang="ru"
          aria-label="Русский"
        >RU</.button>
        <label class="staff-button staff-icon-button staff-theme-toggle">
          <input
            type="checkbox"
            id="theme-toggle-login"
            phx-hook="ThemeToggle"
            class="sr-only"
            aria-label={gettext("Dark theme")}
            value="dark"
          />
          <.icon name="hero-sun" class="size-4 dark:hidden" />
          <.icon name="hero-moon" class="hidden size-4 dark:inline-block" />
        </label>
      </div>

      <section data-slot="card" class="staff-card w-full max-w-sm p-6 sm:p-8">
        <div class="mb-7">
          <div class="mb-5 flex items-center gap-2 text-sm font-semibold">
            <img src={~p"/images/admin/icon.svg"} alt="" class="size-6" /> Delivest
          </div>
          <h1 class="text-2xl font-semibold tracking-tight">{gettext("Log in")}</h1>
          <p class="staff-muted mt-2 text-sm">
            {gettext("Sign in to your account to continue")}
          </p>
        </div>

        <div
          :if={@error_message || Phoenix.Flash.get(@flash, :error)}
          id="staff-login-error"
          role="alert"
          class="staff-alert mb-5"
        >
          <.icon name="hero-exclamation-circle" class="size-4 shrink-0" />
          <span>{@error_message || Phoenix.Flash.get(@flash, :error)}</span>
        </div>

        <.form
          id="user"
          for={@form}
          action={~p"/staff/auth/log_in"}
          phx-change="validate"
          phx-submit="submit"
          phx-trigger-action={@trigger_action}
          class="staff-login-fields flex flex-col gap-4"
        >
          <.input
            field={@form[:login]}
            type="text"
            autocomplete="username"
            label={gettext("login")}
            class="staff-input"
            error_class="staff-input-error"
          />
          <.input
            field={@form[:password]}
            type="password"
            autocomplete="current-password"
            label={gettext("Password")}
            class="staff-input"
            error_class="staff-input-error"
          />
          <.button
            type="submit"
            variant="primary"
            id="staff-login-submit"
            class="mt-1 w-full phx-submit-loading:opacity-70"
          >
            {gettext("Log in")}
            <.icon name="hero-arrow-right" class="size-4" />
          </.button>
        </.form>
      </section>
    </div>
    """
  end
end
