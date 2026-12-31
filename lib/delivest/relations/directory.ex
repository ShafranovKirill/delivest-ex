defmodule Delivest.Relations.Directory do
  @moduledoc "Compiled catalog of directed catalog ownership relations."
  use Relix.Relations.Registry,
    providers: [ownership: Delivest.Relations.Ownership, links: Delivest.Relations.Links]
end
