import { completeCommand, isComplete, matchCommands } from "./commands.js";
import { streamSse } from "./sse.js";

const $ = (id) => document.getElementById(id);
const state = {
  token: localStorage.getItem("aip.token") || "",
  user: localStorage.getItem("aip.user") || "",
  threadId: localStorage.getItem("aip.thread") || "",
  busy: false,
  abort: null,
  commands: [],
};
const menu = { items: [], index: 0 };

function setStatus(text, kind = "") {
  $("status").textContent = text;
  $("status").className = `status ${kind}`;
}

async function api(path, options = {}) {
  const res = await fetch(path, {
    ...options,
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${state.token}`, ...options.headers },
  });
  if (res.status === 401) {
    setStatus("phiên hết hạn, đăng nhập lại", "error");
    throw new Error("unauthorized");
  }
  if (!res.ok) throw new Error(`${res.status}: ${(await res.json().catch(() => ({}))).detail || res.statusText}`);
  return res.json();
}

function addMessage(role, text = "") {
  const el = document.createElement("div");
  el.className = `msg ${role}`;
  el.textContent = text;
  $("messages").append(el);
  $("messages").scrollTop = $("messages").scrollHeight;
  return el;
}

function showConfirm(interrupt) {
  $("confirm-text").textContent = interrupt.message || JSON.stringify(interrupt);
  $("confirm").hidden = false;
}

async function runStream(url, body) {
  state.busy = true;
  state.abort = new AbortController();
  $("confirm").hidden = true;
  const bubble = addMessage("assistant");
  setStatus("đang stream…", "busy");
  try {
    await streamSse(url, {
      body,
      token: state.token,
      signal: state.abort.signal,
      onEvent: (event, data) => {
        if (event === "thread") {
          state.threadId = data.thread_id;
          localStorage.setItem("aip.thread", state.threadId);
        } else if (event === "token") {
          bubble.textContent += data.text;
        } else if (event === "confirm") {
          showConfirm(data.interrupt);
        } else if (event === "error") {
          bubble.classList.add("error");
          bubble.textContent += `\n[lỗi] ${data.message}`;
        }
      },
    });
    setStatus("sẵn sàng", "ok");
  } catch (err) {
    bubble.classList.add("error");
    bubble.textContent += `\n[mất kết nối] ${err.message}`;
    setStatus("ngắt kết nối", "error");
  } finally {
    if (!bubble.textContent) bubble.remove(); // turn paused at a confirm card
    state.busy = false;
    loadJobs().catch(() => {});
  }
}

async function loadThread() {
  $("messages").replaceChildren();
  $("confirm").hidden = true;
  if (!state.threadId) return;
  try {
    const t = await api(`/api/threads/${state.threadId}`);
    for (const m of t.messages) addMessage(m.role, m.content);
    if (t.pending) showConfirm(t.pending.value);
  } catch {
    state.threadId = "";
    localStorage.removeItem("aip.thread");
  }
}

async function loadJobs() {
  if (!state.token) return;
  const jobs = await api("/api/jobs?limit=20");
  const rows = jobs.map((j) => {
    const tr = document.createElement("tr");
    tr.className = j.status;
    for (const v of [j.type, j.status, new Date(j.created_at).toLocaleTimeString()]) {
      const td = document.createElement("td");
      td.textContent = v;
      tr.append(td);
    }
    tr.onclick = async () => {
      $("job-detail").textContent = JSON.stringify(await api(`/api/jobs/${j.id}`), null, 2);
    };
    return tr;
  });
  $("jobs").replaceChildren(...rows);
}

async function loadCommands() {
  state.commands = await api("/api/commands").catch(() => []); // chat works without the menu
}

function renderMenu(items, index = 0) {
  Object.assign(menu, { items, index });
  const input = $("chat-input");
  $("command-menu").replaceChildren(...items.map((command, i) => {
    const li = document.createElement("li");
    li.id = `command-${command.name}`;
    li.setAttribute("role", "option");
    li.setAttribute("aria-selected", String(i === index));
    for (const [cls, text] of [["name", `/${command.name}`], ["hint", command.args_hint], ["desc", command.description]]) {
      const span = document.createElement("span");
      span.className = cls;
      span.textContent = text;
      li.append(span);
    }
    li.onmousedown = (evt) => evt.preventDefault(); // keep focus in the input
    li.onclick = () => pickCommand(command);
    return li;
  }));
  $("command-menu").hidden = !items.length;
  input.setAttribute("aria-expanded", String(items.length > 0));
  if (items.length) {
    input.setAttribute("aria-activedescendant", `command-${items[index].name}`);
    $("command-menu").children[index].scrollIntoView({ block: "nearest" });
  } else {
    input.removeAttribute("aria-activedescendant");
  }
}

function pickCommand(command) {
  $("chat-input").value = completeCommand(command);
  renderMenu([]);
  $("chat-input").focus();
}

function onChatKeydown(evt) {
  const { items, index } = menu;
  if (!items.length || evt.isComposing) return; // isComposing: Vietnamese/Japanese input methods
  if (evt.key === "ArrowDown" || evt.key === "ArrowUp") {
    const step = evt.key === "ArrowDown" ? 1 : -1;
    renderMenu(items, (index + step + items.length) % items.length);
  } else if (evt.key === "Escape") {
    renderMenu([]);
  } else if ((evt.key === "Tab" && !evt.shiftKey) || evt.key === "Enter") {
    if (evt.key === "Enter" && isComplete(items[index], $("chat-input").value)) return; // full name typed: send
    pickCommand(items[index]);
  } else {
    return;
  }
  evt.preventDefault();
}

async function login(evt) {
  evt.preventDefault();
  const pasted = $("token").value.trim();
  try {
    if (pasted) {
      state.token = pasted;
      state.user = (await api("/api/me")).user;
    } else {
      const res = await fetch("/api/auth/demo-token", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ user: $("user").value.trim() }),
      });
      if (!res.ok) throw new Error(`demo login unavailable (${res.status}); paste a token`);
      Object.assign(state, await res.json());
    }
    localStorage.setItem("aip.token", state.token);
    localStorage.setItem("aip.user", state.user);
    await boot();
  } catch (err) {
    setStatus(err.message, "error");
  }
}

async function boot() {
  $("whoami").textContent = state.user ? `👤 ${state.user}` : "";
  if (!state.token) return setStatus("chưa đăng nhập");
  setStatus("sẵn sàng", "ok");
  await loadCommands();
  await loadThread();
  await loadJobs();
}

$("login").addEventListener("submit", login);
$("chat-form").addEventListener("submit", (evt) => {
  evt.preventDefault();
  const text = $("chat-input").value.trim();
  if (!text || state.busy || !state.token) return;
  $("chat-input").value = "";
  renderMenu([]);
  addMessage("user", text);
  runStream("/api/chat", { message: text, thread_id: state.threadId || null });
});
$("chat-input").addEventListener("input", () => renderMenu(matchCommands(state.commands, $("chat-input").value)));
$("chat-input").addEventListener("keydown", onChatKeydown);
$("chat-input").addEventListener("blur", () => renderMenu([]));
$("approve").onclick = () => runStream(`/api/threads/${state.threadId}/resume`, { approved: true });
$("reject").onclick = () => runStream(`/api/threads/${state.threadId}/resume`, { approved: false });
$("new-thread").onclick = () => {
  state.abort?.abort();
  state.threadId = "";
  localStorage.removeItem("aip.thread");
  loadThread();
};
$("refresh").onclick = () => loadJobs().catch((e) => setStatus(e.message, "error"));
$("job-form").addEventListener("submit", async (evt) => {
  evt.preventDefault();
  try {
    await api("/api/jobs", { method: "POST", body: JSON.stringify({ type: $("job-type").value, params: {} }) });
    await loadJobs();
  } catch (err) {
    setStatus(err.message, "error");
  }
});
setInterval(() => !state.busy && loadJobs().catch(() => {}), 5000);
window.addEventListener("offline", () => setStatus("mất mạng", "error"));
boot();
