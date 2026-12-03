import "phoenix_html";
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import { ThemeToggle } from "./hooks/theme_toggle";

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: { _csrf_token: document.querySelector('meta[name="csrf-token"]').content },
  hooks: { ThemeToggle },
});

liveSocket.connect();
window.liveSocket = liveSocket;
