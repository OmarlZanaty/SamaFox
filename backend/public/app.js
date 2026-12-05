/* ============================================================
   SMAFOX ADMIN DASHBOARD — app.js
   ============================================================ */

"use strict";

// ---- CONSTANTS ----
const LS_API = "sf_admin_dashboard_api";
const LS_AUTH_TOKEN = "sf_admin_dashboard_token";

// ---- DOM REFS ----
const apiEl          = document.getElementById("apiBase");
const apiBaseText    = document.getElementById("apiBaseText");
const authLabel      = document.getElementById("authLabel");
const authDot        = document.getElementById("authDot");
const toast          = document.getElementById("toast");
let liveMode = true;
let liveTimer = null;
let lastUsersRows = [];
let lastTransactionsRows = [];
let lastTopupsRows = [];
let lastReportsRows = [];
let lastLeaderboardRows = [];
let changeIdUserId = null;
let changeIdTargetCell = null;

// ============================================================
// NAVIGATION
// ============================================================
const navItems   = document.querySelectorAll(".nav-item");
const sections   = document.querySelectorAll(".section");
const pageTitle  = document.getElementById("pageTitle");

const sectionTitles = {
  lucky:     "إدارة المحظوظ",
  features:  "منح المميزات",
  targets:   "Target المضيف",
  audit:     "سجل المراجعة",
  targetlog: "سجل تعديلات التارجت",
  overview:  "نظرة عامة",
  users:     "المستخدمين",
  rooms:     "الغرف",
  agencies:  "وكالات الشحن",
  advanced:  "ميزات الأدمن",
  store:     "إدارة المتجر",
  vip:       "مستويات VIP",
  levels:    "مستويات LV",
  cp:        "CP — العلاقة",
  backgrounds: "الخلفيات",
  admins:    "المشرفون",
  staff:     "👑 نظام الإدارة",
  rewards:   "المكافآت",
  games:     "إدارة اقتصاد الألعاب",
  moderation: "الرسائل والحظر",
  nameImageBans: "حظر الاسم والصور",
  settings:  "الإعدادات",
  perms:     "الصلاحيات المالية",
  giftlists: "قوائم الهدايا",
  emojilists: "قوائم الإيموجي",
};

navItems.forEach(item => {
  item.addEventListener("click", e => {
    e.preventDefault();
    const sec = item.dataset.section;
    navigate(sec);
  });
});

function navigate(sec) {
  navItems.forEach(i => i.classList.toggle("active", i.dataset.section === sec));
  sections.forEach(s => s.classList.toggle("active", s.id === `section-${sec}`));
  pageTitle.textContent = sectionTitles[sec] || sec;
  if (sec === "vip") loadVipLevels().catch(e => showToast("خطأ: " + e.message));
  if (sec === "levels") loadLvLevels().catch(e => showToast("خطأ: " + e.message));
  if (sec === "cp") loadCpPanel().catch(e => showToast("خطأ: " + e.message));
  if (sec === "backgrounds") loadBackgrounds().catch(e => showToast("خطأ: " + e.message));
  if (sec === "admins") loadAdmins().catch(e => showToast("خطأ: " + e.message));
  if (sec === "staff") window.staffLoad?.().catch(e => showToast("خطأ: " + e.message));
  if (sec === "rewards") loadRewards().catch(e => showToast("خطأ: " + e.message));
  if (sec === "nameImageBans") loadNameImageBans().catch(e => showToast("خطأ: " + e.message));
  // 2026-09-26 pages live in economy-admin.js.
  if (sec === "games") {
    window.econLoadGames?.().catch(e => showToast("خطأ: " + e.message));
    loadGamesRtp().catch(e => showToast("خطأ: " + e.message));
  }
  if (sec === "lucky") window.lkLoad?.().catch(e => showToast("خطأ: " + e.message));
  if (sec === "cp") window.cpEconLoad?.().catch(e => showToast("خطأ: " + e.message));
  if (sec === "features") window.ftInit?.();
  if (sec === "audit") window.auLoad?.(1).catch(e => showToast("خطأ: " + e.message));
  if (sec === "targetlog") tlLoad(1).catch(e => showToast("خطأ: " + e.message));
  if (sec === "moderation") loadModeration().catch(e => showToast("خطأ: " + e.message));
  window.spec52Load?.(sec);
  if (sec === "settings") { try { window.loadCpSettings && window.loadCpSettings(); } catch (_) {} try { window.loadTargetTiers && window.loadTargetTiers(); } catch (_) {} try { window.loadTargetSellPolicy && window.loadTargetSellPolicy(); } catch (_) {} try { window.loadCoinFreeze && window.loadCoinFreeze(); } catch (_) {} }
}

// ============================================================
// SIDEBAR TOGGLE (mobile)
// ============================================================
const sidebar       = document.getElementById("sidebar");
const sidebarToggle = document.getElementById("sidebarToggle");

// Tap-anywhere-outside backdrop. Created once and reused; on desktop the CSS
// hides it entirely, so it costs nothing there.
const sidebarBackdrop = document.createElement("div");
sidebarBackdrop.className = "sidebar-backdrop";
document.body.appendChild(sidebarBackdrop);

function setSidebar(open) {
  sidebar.classList.toggle("open", open);
  sidebarBackdrop.classList.toggle("show", open);
  // Stop the page scrolling behind the open drawer.
  document.body.style.overflow = open ? "hidden" : "";
}

sidebarToggle.addEventListener("click", () => {
  setSidebar(!sidebar.classList.contains("open"));
});

sidebarBackdrop.addEventListener("click", () => setSidebar(false));

// Picking a section closes the drawer on phones — otherwise it covers the
// content the user just asked for.
document.querySelectorAll(".nav-item").forEach((item) => {
  item.addEventListener("click", () => {
    if (window.matchMedia("(max-width: 768px)").matches) setSidebar(false);
  });
});

// Rotating to landscape / resizing past the breakpoint must not leave the page
// stuck with a hidden scrollbar.
window.addEventListener("resize", () => {
  if (!window.matchMedia("(max-width: 768px)").matches) setSidebar(false);
});

// ============================================================
// UTILITY HELPERS
// ============================================================
let toastTimer = null;

function showToast(msg, type = "default") {
  toast.textContent = msg;
  toast.className = "toast show";
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => toast.classList.remove("show"), 2800);
}

function normalizeApiBase(raw) {
  let base = (raw || "").trim();
  if (!base) return "";

  if (!/^https?:\/\//i.test(base)) {
    base = "http://" + base;
  }

  // Repair frequent malformed inputs:
  // - "http://host/:3000" -> "http://host:3000"
  // - "http://host/3000"  -> "http://host:3000"
  base = base.replace(/^(https?:\/\/[^/]+)\/:(\d+)(.*)$/i, "$1:$2$3");
  base = base.replace(/^(https?:\/\/[^/:?#]+)\/(\d{2,5})(?=\/|$)(.*)$/i, "$1:$2$3");

  try {
    const u = new URL(base);
    const cleanPath = (u.pathname || "").replace(/\/+$/, "");
    return `${u.protocol}//${u.host}${cleanPath}`;
  } catch {
    return base.replace(/\/+$/, "");
  }
}

function getDefaultApiBase() {
  const origin = String(window.location.origin || "").replace(/\/+$/, "");
  if (!origin) return "";
  if (origin.endsWith("/api/v1")) return origin;
  return origin + "/api/v1";
}


function getApiBase() {
  return normalizeApiBase(apiEl.value);
}
function getStoredToken() {
  return localStorage.getItem(LS_AUTH_TOKEN) || "";
}

function setStoredToken(token) {
  if (token) localStorage.setItem(LS_AUTH_TOKEN, token);
  else localStorage.removeItem(LS_AUTH_TOKEN);
}

function getApiBaseCandidates() {
  const base = getApiBase();
  if (!base) return [];

  const normalized = base.replace(/\/+$/, "");
  const candidates = [];

  if (normalized.endsWith("/api/v1")) {
    candidates.push(normalized);
    candidates.push(normalized.slice(0, -"/api/v1".length));
  } else {
    // Prefer versioned APIs first to avoid noisy 404s on deployments
    // that only expose routes under /api/v1.
    candidates.push(normalized + "/api/v1");
    candidates.push(normalized);
  }

  return [...new Set(candidates.filter(Boolean))];
}

// A multipart upload used to look hung: fetch gives no progress, and the
// server now also compresses what it receives (a 16 MB clip takes a few
// seconds to shrink). So every FormData request shows a real progress bar
// and, once the bytes are up, "جارٍ المعالجة" until the server answers.
function uploadWithProgress(url, formData, headers) {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    xhr.open("POST", url);
    xhr.withCredentials = true;
    Object.entries(headers || {}).forEach(([k, v]) => xhr.setRequestHeader(k, v));
    const bar = document.getElementById("uploadBar");
    const fill = document.getElementById("uploadBarFill");
    const label = document.getElementById("uploadBarLabel");
    const show = (pct, text) => {
      if (!bar) return;
      bar.style.display = "block";
      fill.style.width = pct + "%";
      label.textContent = text;
    };
    show(0, "جارٍ الرفع…");
    xhr.upload.onprogress = (e) => {
      if (!e.lengthComputable) return;
      const pct = Math.round((100 * e.loaded) / e.total);
      show(pct, pct >= 100 ? "جارٍ المعالجة على السيرفر…" : `جارٍ الرفع ${pct}%`);
    };
    xhr.onerror = () => { if (bar) bar.style.display = "none"; reject(new TypeError("network")); };
    xhr.onload = () => {
      if (bar) bar.style.display = "none";
      resolve({ ok: xhr.status >= 200 && xhr.status < 300, status: xhr.status, text: () => Promise.resolve(xhr.responseText) });
    };
    xhr.send(formData);
  });
}

async function fetchWithBaseFallback(path, opts = {}) {
  const candidates = getApiBaseCandidates();
  if (!candidates.length) throw new Error("يرجى إدخال قاعدة الـ API");

  let lastError = null;

  for (const base of candidates) {
    const token = getStoredToken();
    const authHeaders = token ? { Authorization: `Bearer ${token}` } : {};
    let res;

    try {
      const headers = Object.assign({ Accept: "application/json" }, authHeaders, opts.headers || {});
      res = (opts.body instanceof FormData)
        ? await uploadWithProgress(base + path, opts.body, headers)
        : await fetch(base + path, { ...opts, credentials: "include", headers });
    } catch (e) {
      lastError = e instanceof Error ? e : new Error(String(e));
      continue;
    }

    const text = await res.text();
    let data = null;
    try { data = text ? JSON.parse(text) : null; } catch { data = { raw: text }; }

    if (res.ok) return data;

    const apiError =
      typeof data?.error === "string"
        ? data.error
        : (data?.error && typeof data.error.message === "string" ? data.error.message : "");
    const apiMessage = typeof data?.message === "string" ? data.message : "";
    const rawText = typeof data?.raw === "string" ? data.raw.trim() : "";
    const detail = apiMessage || apiError || rawText || "";
    const msg = detail ? `HTTP ${res.status}: ${detail}` : `HTTP ${res.status}`;

    lastError = Object.assign(new Error(msg), { status: res.status });

    if (res.status !== 404) {
      throw lastError;
    }
  }

  throw lastError || new Error("تعذر الوصول إلى الـ API");
}

function fmtDate(s) {
  if (!s) return "—";
  try { return new Date(s).toISOString().replace("T", " ").slice(0, 19); }
  catch { return s; }
}

function escapeHtml(str) {
  return String(str ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#039;");
}

function normalizeGiftImageUrl(url) {
  const value = String(url || "").trim();
  if (!value) return "";
  if (/^https?:\/\//i.test(value)) return value;
  if (value.startsWith("/uploads/")) return value;
  return "";
}

function downloadCSV(filename, rows) {
  if (!rows || !rows.length) return showToast("لا توجد بيانات للتصدير");
  const headers = Object.keys(rows[0]);
  const csv = [headers.join(',')].concat(
    rows.map((r) => headers.map((h) => `"${String(r[h] ?? '').replaceAll('"', '""')}"`).join(',')),
  ).join('\n');
  const blob = new Blob([csv], { type: 'text/csv;charset=utf-8;' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url; a.download = filename; a.click();
  URL.revokeObjectURL(url);
}

let confirmHandler = null;
window.openConfirmModal = function(title, text, onYes) {
  document.getElementById('confirmTitle').textContent = title || 'تأكيد الإجراء';
  document.getElementById('confirmText').textContent = text || 'هل أنت متأكد؟';
  confirmHandler = onYes;
  document.getElementById('confirmModal').classList.remove('hidden');
};
window.closeConfirmModal = function() {
  document.getElementById('confirmModal').classList.add('hidden');
  confirmHandler = null;
};
document.getElementById('confirmYesBtn')?.addEventListener('click', async () => {
  try { if (confirmHandler) await confirmHandler(); } finally { closeConfirmModal(); }
});

window.openDisplayIdModal = function(userId, btnEl) {
  changeIdUserId = Number(userId);
  changeIdTargetCell = btnEl?.closest('tr')?.querySelector('.js-display-id') || null;
  const input = document.getElementById('newDisplayIdInput');
  if (input) input.value = '';
  document.getElementById('displayIdModal')?.classList.remove('hidden');
};
window.closeDisplayIdModal = function() {
  document.getElementById('displayIdModal')?.classList.add('hidden');
  changeIdUserId = null;
  changeIdTargetCell = null;
};
window.confirmDisplayIdChange = async function() {
  const input = document.getElementById('newDisplayIdInput');
  const newDisplayId = Number(input?.value || 0);
  if (!changeIdUserId) return;
  if (!Number.isSafeInteger(newDisplayId) || newDisplayId < 1 || newDisplayId > 2147483647) {
    showToast('الـ ID لازم يكون رقم صحيح من 1 إلى 2147483647');
    return;
  }
  try {
    await apiFetchAny([
      `/admin-dashboard/users/${changeIdUserId}/display-id`,
      `/admin/users/${changeIdUserId}/display-id`,
    ], 'PATCH', { newDisplayId });
    if (changeIdTargetCell) changeIdTargetCell.textContent = `#${newDisplayId}`;
    showToast('تم تحديث رقم المستخدم');
    closeDisplayIdModal();
  } catch (e) {
    showToast(e?.message || 'فشل تحديث رقم المستخدم');
  }
};



function statusBadge(s) {
  const map = {
    approved: ["badge badge-approved", "مقبولة"],
    rejected: ["badge badge-rejected", "مرفوضة"],
    pending:  ["badge badge-pending",  "قيد المراجعة"],
  };
  const [cls, label] = map[s] || map.pending;
  return `<span class="${cls}">${label}</span>`;
}

function statusText(s) {
  const map = { approved: "مقبولة", rejected: "مرفوضة", pending: "قيد المراجعة" };
  return map[s] || "قيد المراجعة";
}

// ============================================================
// API FETCH (cookie-based)
// ============================================================
async function apiFetch(path, methodOrOpts = {}, body) {
  if (typeof methodOrOpts === "string") {
    return fetchWithBaseFallback(path, {
      method: methodOrOpts,
      headers: { "Content-Type": "application/json", Accept: "application/json" },
      body: body == null ? undefined : JSON.stringify(body),
    });
  }
  return fetchWithBaseFallback(path, methodOrOpts);
}

async function apiFetchAny(paths, methodOrOpts = {}, body) {
  const list = Array.isArray(paths) ? paths : [paths];
  let lastErr = null;

  for (const path of list) {
    try {
      return await apiFetch(path, methodOrOpts, body);
    } catch (e) {
      lastErr = e;
      if (e?.status !== 404) throw e;
    }
  }

  throw lastErr || new Error("تعذر الوصول إلى المسار");
}

// ============================================================
// AUTH
// ============================================================
async function doLogin(email, password) {
  try {
    const d = await fetchWithBaseFallback("/admin-dashboard-auth/login", {
      method: "POST",
      headers: { "Content-Type": "application/json", Accept: "application/json" },
      body: JSON.stringify({ email, password }),
    });
    setStoredToken("");
    return d;
  } catch (_err) {
    const d = await fetchWithBaseFallback("/auth/login", {
      method: "POST",
      headers: { "Content-Type": "application/json", Accept: "application/json" },
      body: JSON.stringify({ email, password }),
    });
    const token = d?.accessToken || d?.token || d?.data?.accessToken || d?.data?.token;
    if (!token) throw new Error("Login succeeded but token missing");
    setStoredToken(token);
    return d;
  }
}

async function doLogout() {
  setStoredToken("");
  try {
    await fetchWithBaseFallback("/admin-dashboard-auth/logout", {
      method: "POST",
      headers: { Accept: "application/json" },
    });
  } catch {
    // ignore cookie logout failures in token mode
  }
}

function setAuthState(online, label) {
  authDot.classList.toggle("online", online);
  authLabel.textContent = label;
}

async function checkAuth() {
  const token = getStoredToken();
  if (token) {
    try {
      await apiFetch("/admin/users?page=1&limit=1");
      setAuthState(true, "متصل ✓");
      return true;
    } catch {
      setStoredToken("");
    }
  }
  try {
    await apiFetch("/admin-dashboard-auth/status");
    setAuthState(true, "متصل ✓");
    return true;
  } catch {
    setAuthState(false, "غير مسجل");
    return false;
  }
}

// ============================================================
// LOADERS
// ============================================================

// --- OVERVIEW ---
async function loadOverview() {
  const d    = await apiFetch("/admin-dashboard/overview");
  const data = d.data || {};
  document.getElementById("ovUsers").textContent    = data.usersCount    ?? "--";
  document.getElementById("ovRooms").textContent    = data.roomsCount    ?? "--";
  document.getElementById("ovAgencies").textContent = data.agenciesCount ?? "--";
  document.getElementById("ovPending").textContent  = data.pendingAgencies ?? "--";
  loadOverviewSeats().catch(() => {});
}

// Overview card: room list with each room's mic count and a change button.
async function loadOverviewSeats() {
  const tbody = document.querySelector("#ovSeatsTable tbody");
  if (!tbody) return;
  const search = (document.getElementById("ovSeatsSearch")?.value || "").trim();
  const d = await apiFetch("/admin-dashboard/rooms" + (search ? `?search=${encodeURIComponent(search)}` : ""));
  tbody.innerHTML = "";
  const rows = (d.data || []).slice(0, 20);
  if (!rows.length) {
    tbody.innerHTML = '<tr><td colspan="5" class="cell-muted">لا توجد غرف مطابقة</td></tr>';
    return;
  }
  for (const r of rows) {
    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><span class="cell-id">${escapeHtml(r.id ?? "")}</span></td>
      <td>${escapeHtml(r.name ?? "")}</td>
      <td>${escapeHtml(r.owner?.name ?? "—")} <span class="cell-muted">#${escapeHtml(r.owner?.displayId ?? r.owner?.id ?? "")}</span></td>
      <td><strong>${r.maxSeats ?? "—"}</strong></td>
      <td><button class="btn-ok" onclick="setRoomSeats(${r.id}, ${Number(r.maxSeats) || 0})">تغيير</button></td>`;
    tbody.appendChild(tr);
  }
}
window.loadOverviewSeats = loadOverviewSeats;

// --- USERS ---
async function loadUsers() {
  const page  = Number(document.getElementById("usersPage").value  || 1);
  const limit = Number(document.getElementById("usersLimit").value || 30);
  const search = (document.getElementById("usersSearch")?.value || "").trim();
  const q     = `?page=${encodeURIComponent(page)}&limit=${encodeURIComponent(limit)}&search=${encodeURIComponent(search)}`;

  const d     = await apiFetch("/admin-dashboard/users" + q);
  const tbody = document.querySelector("#usersTable tbody");
  tbody.innerHTML = "";

  const rows = d.data || [];
  lastUsersRows = rows;
  for (const u of rows) {
    const tr = document.createElement("tr");
    const displayIdValue = Number(u.displayId || 0) >= 10000 ? `#${u.displayId}` : "—";
    tr.innerHTML = `
      <td><span class="cell-id">${escapeHtml(u.displayId ?? u.id ?? "")}</span><small class="cell-muted"> #${escapeHtml(u.id)}</small></td>
      <td><span class="cell-id js-display-id">${escapeHtml(displayIdValue)}</span></td>
      <td>${escapeHtml(u.name ?? "")}</td>
      <td><span class="cell-muted">${escapeHtml(u.email ?? "")}</span></td>
      <td><span class="cell-muted">${escapeHtml(u.phone ?? "")}</span></td>
      <td><span class="cell-muted">${escapeHtml(genderLabel(u.gender))}</span></td>
      <td><strong>${u.coinsBalance ?? u.coins ?? 0}</strong></td>
      <td>
        <span class="cell-muted">Lv.${u.level ?? 1} · VIP${u.vipLevel ?? 0}${u.target ? ` · 🎯${u.target.targetGoalCoins}` : ""}</span>
      </td>
      <td>${u.isAdmin ? '<span class="badge badge-admin">أدمن</span>' : ""}</td>
      <td>${
        u.lastDeviceId || u.lastIp
          ? `<div class="cell-muted" title="آخر ظهور: ${fmtDate(u.lastSeenAt)}">`
            + `${u.lastDeviceId ? `<code>${escapeHtml(u.lastDeviceId)}</code><br>` : ""}`
            + `${u.lastIp ? escapeHtml(u.lastIp) : ""}</div>`
            + `<button class="btn-ghost-sm" onclick="banDeviceOf('${escapeHtml(u.lastDeviceId ?? "")}','${escapeHtml(u.lastIp ?? "")}')">حظر الجهاز</button>`
          : '<span class="cell-muted">—</span>'
      }</td>
      <td><span class="cell-muted">${fmtDate(u.createdAt)}</span></td>
      <td>
        <div class="td-actions">
          <button class="btn-ok" onclick="openCoinsModal('${escapeHtml(u.id ?? "")}', 'add')">+ كوينز</button>
          <button class="btn-bad" onclick="openCoinsModal('${escapeHtml(u.id ?? "")}', 'remove')">- كوينز</button>
          <button class="btn-outline" onclick="openDisplayIdModal(${Number(u.id || 0)}, this)">Change ID</button>
          <button class="btn-outline" onclick="openEditProfileModal(${Number(u.id || 0)}, ${JSON.stringify(u.name ?? "").replace(/"/g, '&quot;')}, '${escapeHtml(u.gender ?? "")}', ${u.nameLocked ? "true" : "false"})">تعديل</button>
          <button class="btn-outline" onclick="openHeldItems(${Number(u.displayId ?? u.id)})">الممتلكات / سحب</button>
          <button class="btn-outline" onclick="openProgressionModal(${Number(u.id || 0)}, ${Number(u.level || 1)}, ${Number(u.xp || 0)}, ${Number(u.vipLevel || 0)})">المستوى/VIP</button>
          <button class="btn-bad" onclick="toggleUserBan(${u.id}, ${u.isBanned ? "false" : "true"})">${u.isBanned ? "فك حظر" : "حظر"}</button>
          <button class="btn-bad" onclick="banUserNameImage(${u.id}, 'name')">حظر الاسم</button>
          <button class="btn-bad" onclick="banUserNameImage(${u.id}, 'image')">حظر الصورة</button>
        </div>
      </td>
    `;
    tbody.appendChild(tr);
  }

  const p = d.pagination || {};
  document.getElementById("usersMeta").textContent =
    `الصفحة ${p.page ?? page} / ${p.totalPages ?? "?"} — الإجمالي ${p.total ?? rows.length}`;
}

// --- ROOMS (group 6) ---
async function loadRooms() {
  const search = (document.getElementById("roomSearch")?.value || "").trim();
  const q = search ? `?search=${encodeURIComponent(search)}` : "";
  const d     = await apiFetch("/admin-dashboard/rooms" + q);
  const tbody = document.querySelector("#roomsTable tbody");
  tbody.innerHTML = "";

  const rows = d.data || [];
  for (const r of rows) {
    const ownerName = r.owner?.name ? escapeHtml(r.owner.name) : "—";
    const cover = r.coverImageUrl
      ? `<a class="td-link" href="${r.coverImageUrl}" target="_blank">فتح ↗</a>`
      : "—";
    const status = [
      r.isActive ? `<span class="cell-muted">مفتوحة</span>` : `<span style="color:#e05555">مغلقة</span>`,
      r.isLocked ? `🔒` : ``,
      r.nameLocked ? `📌` : ``,
    ].filter(Boolean).join(" ");
    const toggleBtn = r.isActive
      ? `<button class="btn-bad" onclick="forceCloseRoom(${r.id})">إغلاق</button>`
      : `<button class="btn-ok" onclick="reopenRoom(${r.id})">فتح</button>`;
    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><span class="cell-id">${escapeHtml(r.id ?? "")}</span></td>
      <td>${escapeHtml(r.name ?? "")}</td>
      <td><span class="cell-muted">${escapeHtml(r.type ?? "")}</span></td>
      <td>${status}</td>
      <td>${r.maxSeats ?? "—"} <button class="btn-ok" onclick="setRoomSeats(${r.id}, ${Number(r.maxSeats) || 0})">تغيير</button></td>
      <td>${ownerName} <span class="cell-muted">#${r.owner?.displayId ?? r.owner?.id ?? ""}</span></td>
      <td>${cover}</td>
      <td><span class="cell-muted">${fmtDate(r.createdAt)}</span></td>
      <td>
        <button class="btn-ok" onclick="openEditRoomModal(${r.id}, '${escapeHtml(r.name ?? "").replace(/'/g, "\\'")}', ${!!r.nameLocked})">تعديل</button>
        <button class="btn-ok" onclick="openEditProfileModal(${r.owner?.id ?? 0}, '${escapeHtml(r.owner?.name ?? "").replace(/'/g, "\\'")}', '', ${!!r.owner?.nameLocked})">المالك</button>
        <button class="btn-ok" onclick="openRoomDetails(${r.id})">تفاصيل</button>
        ${toggleBtn}
      </td>
    `;
    tbody.appendChild(tr);
  }
}

// Change a room's mic count (2..24) from the dashboard; the server validates the range.
window.setRoomSeats = async function (roomId, current) {
  const raw = prompt("عدد المايكات الجديد (من 2 لـ 24):", current || "");
  if (raw === null) return;
  const maxSeats = Number(String(raw).trim());
  if (!Number.isInteger(maxSeats) || maxSeats < 2 || maxSeats > 24) return showToast("عدد المايكات لازم يكون من 2 لـ 24");
  try {
    await apiFetch("/room-admin/max-seats", "POST", { roomId, maxSeats });
    showToast("تم تغيير عدد المايكات");
    if (document.querySelector("#roomsTable tbody tr")) await loadRooms();
    await loadOverviewSeats();
  } catch (e) { showToast(e.message); }
};

// Room edit modal (name + nameLocked)
let editRoomId = null;
window.openEditRoomModal = function (roomId, name, nameLocked) {
  editRoomId = roomId;
  document.getElementById("editRoomSub").textContent = `غرفة #${roomId}`;
  document.getElementById("editRoomName").value = name || "";
  document.getElementById("editRoomNameLocked").checked = !!nameLocked;
  document.getElementById("editRoomModal").classList.remove("hidden");
};
window.closeEditRoomModal = function () {
  editRoomId = null;
  document.getElementById("editRoomModal").classList.add("hidden");
};
window.confirmEditRoom = async function () {
  try {
    if (!editRoomId) return;
    const name = document.getElementById("editRoomName").value.trim();
    const nameLocked = document.getElementById("editRoomNameLocked").checked;
    const body = { nameLocked };
    if (name) body.name = name;
    await apiFetch(`/admin-dashboard/rooms/${editRoomId}`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    showToast("✓ تم حفظ تعديلات الغرفة");
    closeEditRoomModal();
    await loadRooms();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to update room"));
  }
};

// Room details modal (who's inside + PIN for locked rooms)
window.openRoomDetails = async function (roomId) {
  try {
    const d = await apiFetch(`/admin-dashboard/rooms/${roomId}/details`);
    const r = d.data || {};
    document.getElementById("roomDetailsSub").textContent =
      `غرفة #${r.id} — ${r.name || ""} (${r.isActive ? "مفتوحة" : "مغلقة"})`;
    const pinEl = document.getElementById("roomDetailsPin");
    pinEl.innerHTML = r.isLocked
      ? `<label class="modal-sub">🔒 غرفة مقفلة — كلمة المرور: <strong style="direction:ltr">${escapeHtml(r.accessCode || "غير محددة")}</strong></label>`
      : `<label class="modal-sub">غرفة غير مقفلة</label>`;
    document.getElementById("roomDetailsCount").textContent = r.membersCount ?? 0;
    const tb = document.querySelector("#roomMembersTable tbody");
    tb.innerHTML = "";
    (r.membersInside || []).forEach((m) => {
      const tr = document.createElement("tr");
      tr.innerHTML = `<td><span class="cell-id">${escapeHtml(m.displayId ?? m.id)}</span></td><td>${escapeHtml(m.name || "")}</td>`;
      tb.appendChild(tr);
    });
    document.getElementById("roomDetailsModal").classList.remove("hidden");
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to load room details"));
  }
};
window.closeRoomDetailsModal = function () {
  document.getElementById("roomDetailsModal").classList.add("hidden");
};

window.reopenRoom = async function (roomId) {
  try {
    await apiFetch(`/admin-dashboard/rooms/${roomId}`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ isActive: true }),
    });
    showToast("✓ تم فتح الغرفة");
    await loadRooms();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to reopen room"));
  }
};

// --- AGENCY REQUESTS (new, awaiting approval) ---
window.loadAgencyRequests = async function () {
  const type = document.getElementById("agencyRequestType")?.value || "";
  const q = `?status=pending${type ? `&type=${encodeURIComponent(type)}` : ""}`;
  const d = await apiFetch("/admin-dashboard/agency-requests" + q);
  const tbody = document.querySelector("#agencyRequestsTable tbody");
  if (!tbody) return;
  tbody.innerHTML = "";
  const rows = d.data || [];
  if (!rows.length) {
    tbody.innerHTML = '<tr><td colspan="8" class="cell-muted" style="text-align:center;padding:14px">لا توجد طلبات قيد المراجعة</td></tr>';
    return;
  }
  for (const r of rows) {
    const typeLabel = r.type === "HOSTING" ? "استضافة" : "شحن";
    const img = r.imageUrl ? `<a class="td-link" href="${r.imageUrl}" target="_blank">عرض</a>` : "—";
    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><span class="cell-id">${r.id}</span></td>
      <td>${escapeHtml(r.user?.name ?? "")} <span class="cell-muted">#${r.user?.displayId ?? r.userId}</span></td>
      <td>${escapeHtml(r.agencyName ?? "")}</td>
      <td><span class="cell-muted">${typeLabel}</span></td>
      <td><span class="cell-muted">${escapeHtml(r.contactInfo ?? "—")}</span></td>
      <td>${img}</td>
      <td><span class="cell-muted">${fmtDate(r.createdAt)}</span></td>
      <td>
        <div class="td-actions">
          <button class="btn-ok"  onclick="reviewAgencyRequest(${r.id}, 'approved')">قبول</button>
          <button class="btn-bad" onclick="reviewAgencyRequest(${r.id}, 'rejected')">رفض</button>
        </div>
      </td>`;
    tbody.appendChild(tr);
  }
};

window.reviewAgencyRequest = async function (id, status) {
  try {
    await apiFetch(`/admin-dashboard/agency-requests/${id}/review`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ status }),
    });
    showToast(status === "approved" ? "✓ تم قبول الوكالة" : "تم رفض الطلب");
    await loadAgencyRequests();
    await loadAgencies();
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

// --- AGENCIES ---
// ============================================================
// B11 — مكافآت الشحن التلقائية: ladder of "charge N coins -> get this".
// ============================================================
let acrItemSelection = new Set();
let acrAllProducts = [];

async function loadAgencyChargeRewards() {
  const tbody = document.querySelector("#agencyChargeRewardsTable tbody");
  if (!tbody) return;

  const [d, productsRes] = await Promise.all([
    apiFetch("/admin-dashboard/agency-charge-rewards"),
    apiFetchAny(["/admin-products/products", "/store/products"]).catch(() => ({ data: [] })),
  ]);
  acrAllProducts = productsRes.data || productsRes.products || [];
  const byId = new Map(acrAllProducts.map((p) => [p.id, p]));

  tbody.innerHTML = "";
  for (const r of d.data || []) {
    const items = (r.rewardItemIds || [])
      .map((id) => byId.get(id)?.name)
      .filter(Boolean)
      .map(escapeHtml)
      .join("، ");
    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><strong>${Number(r.thresholdCoins ?? 0).toLocaleString("en-US")}</strong></td>
      <td>${Number(r.rewardCoins ?? 0).toLocaleString("en-US")}</td>
      <td><span class="cell-muted">${items || "—"}</span></td>
      <td><span class="cell-muted">${r.agencyId ? "#" + r.agencyId : "كل الوكالات"}</span></td>
      <td><button class="btn-bad" onclick="deleteAgencyChargeReward(${r.id})">حذف</button></td>
    `;
    tbody.appendChild(tr);
  }
}

window.openAcrItemsModal = function () {
  const listEl = document.getElementById("acrItemsList");
  listEl.innerHTML = acrAllProducts.length
    ? acrAllProducts.map((p) => `
        <label style="display:flex;align-items:center;gap:8px;padding:4px 2px;cursor:pointer">
          <input type="checkbox" class="acr-item-check" value="${p.id}" ${acrItemSelection.has(p.id) ? "checked" : ""} />
          <span>${escapeHtml(p.name)}</span>
          <span class="cell-muted">${VIP_REWARD_TYPE_LABELS[p.type] || p.type}</span>
        </label>`).join("")
    : '<p class="cell-muted">لا توجد منتجات — أضف منتجات أولاً</p>';
  document.getElementById("acrItemsModal").classList.remove("hidden");
};

window.closeAcrItemsModal = function () {
  document.getElementById("acrItemsModal").classList.add("hidden");
};

window.confirmAcrItems = function () {
  acrItemSelection = new Set(
    [...document.querySelectorAll(".acr-item-check:checked")].map((el) => el.value),
  );
  const btn = document.getElementById("acr_items_btn");
  if (btn) btn.textContent = `🎁 منتجات (${acrItemSelection.size})`;
  closeAcrItemsModal();
};

window.saveAgencyChargeReward = async function () {
  try {
    const thresholdCoins = Number(document.getElementById("acr_threshold").value);
    const rewardCoins = Number(document.getElementById("acr_coins").value || 0);
    const agencyRaw = document.getElementById("acr_agency").value.trim();
    if (!thresholdCoins || thresholdCoins <= 0) return showToast("❗ أدخل عتبة شحن صحيحة");
    if (rewardCoins <= 0 && acrItemSelection.size === 0) {
      return showToast("❗ حدد كوينزات أو منتجات للمكافأة");
    }
    await apiFetch("/admin-dashboard/agency-charge-rewards", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        thresholdCoins,
        rewardCoins,
        rewardItemIds: [...acrItemSelection],
        agencyId: agencyRaw === "" ? null : Number(agencyRaw),
      }),
    });
    document.getElementById("acr_threshold").value = "";
    document.getElementById("acr_coins").value = "";
    document.getElementById("acr_agency").value = "";
    acrItemSelection = new Set();
    const btn = document.getElementById("acr_items_btn");
    if (btn) btn.textContent = "🎁 منتجات (0)";
    showToast("✓ تم حفظ درجة المكافأة");
    await loadAgencyChargeRewards();
  } catch (e) {
    showToast("❌ " + e.message);
  }
};

window.deleteAgencyChargeReward = async function (id) {
  if (!confirm("حذف درجة المكافأة؟")) return;
  try {
    await apiFetch(`/admin-dashboard/agency-charge-rewards/${id}`, { method: "DELETE" });
    showToast("✓ تم الحذف");
    await loadAgencyChargeRewards();
  } catch (e) {
    showToast("❌ " + e.message);
  }
};

async function loadAgencies() {
  try { await loadAgencyRequests(); } catch (_) {}
  try { await loadAgencyChargeRewards(); } catch (_) {}

  // #23: "assigned by me" is a separate, unfiltered view — the agencies this
  // specific admin directly created via تعيين وكالة مباشرة.
  const onlyMine = document.getElementById("assignedByMeFilter")?.checked;
  let d;
  if (onlyMine) {
    d = await apiFetch("/admin-dashboard/agencies/assigned-by-me");
  } else {
    const status = document.getElementById("agencyStatus").value;
    const type   = document.getElementById("agencyType")?.value || "";
    const search = (document.getElementById("agencySearch")?.value || "").trim();
    const params = new URLSearchParams();
    if (status) params.set("status", status);
    if (type)   params.set("type", type);
    if (search) params.set("search", search);
    const qs = params.toString();
    d = await apiFetch("/admin-dashboard/charging-agencies" + (qs ? `?${qs}` : ""));
  }
  const tbody  = document.querySelector("#agenciesTable tbody");
  tbody.innerHTML = "";

  const rows = d.data || [];
  for (const a of rows) {
    const userName = a.user?.name ? escapeHtml(a.user.name) : "—";
    const imgs = [
      a.agencyImageUrl ? `<a class="td-link" href="${a.agencyImageUrl}" target="_blank">الوكالة</a>` : "",
      a.idFrontUrl     ? `<a class="td-link" href="${a.idFrontUrl}"     target="_blank">أمام</a>`    : "",
      a.idBackUrl      ? `<a class="td-link" href="${a.idBackUrl}"      target="_blank">خلف</a>`     : "",
    ].filter(Boolean).join(" · ");
    const safeName = escapeHtml(a.agencyName ?? "").replace(/'/g, "\\'");

    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><span class="cell-id">${a.id ?? ""}</span></td>
      <td>${userName} <span class="cell-muted">#${a.user?.displayId ?? a.userId ?? ""}</span></td>
      <td>
        ${escapeHtml(a.agencyName ?? "")} ${a.nameLocked ? "📌" : ""}
        ${a.type === "HOSTING" ? "" : `<div class="cell-muted">رصيد المحفظة: ${Number(a.balanceCoins ?? 0).toLocaleString("en-US")}</div>`}
      </td>
      <td><span class="cell-muted">${a.type === "HOSTING" ? "استضافة" : "شحن"}</span></td>
      <td><span class="cell-muted">${escapeHtml(a.phoneNumber ?? "")}</span></td>
      <td>${statusBadge(a.status ?? "pending")}</td>
      <td>${
        a.type === "HOSTING"
          ? '<span class="cell-muted">—</span>'
          : `<strong>${Number(a.selfChargeCount ?? 0).toLocaleString("en-US")}</strong> مرة`
            + `<div class="cell-muted">${Number(a.selfChargeCoins ?? 0).toLocaleString("en-US")} كوينز</div>`
      }</td>
      <td>${
        a.type === "HOSTING"
          ? '<span class="cell-muted">—</span>'
          : `<strong>${Number(a.chargingTargetCoins ?? 0).toLocaleString("en-US")}</strong>`
            + `<div class="cell-muted">من ${Number(a.chargingTargetGoal ?? 0).toLocaleString("en-US")}</div>`
      }</td>
      <td>${imgs || "—"}</td>
      <td><span class="cell-muted">${fmtDate(a.createdAt)}</span></td>
      <td>
        <div class="td-actions">
          <button class="btn-ok"      onclick="setAgencyStatus(${a.id}, 'approved')">قبول</button>
          <button class="btn-bad"     onclick="setAgencyStatus(${a.id}, 'rejected')">رفض</button>
          <button class="btn-ghost-sm" onclick="setAgencyStatus(${a.id}, 'pending')">مراجعة</button>
          <button class="btn btn-outline" onclick="openEditAgencyModal(${a.id}, '${safeName}', ${!!a.nameLocked})">تعديل</button>
          <button class="btn btn-outline" onclick="showAgencyMembers(${a.id}, '${safeName}')">الأعضاء</button>
          <button class="btn btn-outline" onclick="setAgencyTarget(${a.id}, '${safeName}', ${Number(a.targetCoins ?? 0)})">التارجت</button>
          ${a.type === "HOSTING" ? "" : `<button class="btn btn-outline" onclick="showAgencyCharges(${a.id}, '${safeName}')">الشحنات</button>`}
          ${a.type === "HOSTING" ? "" : `<button class="btn btn-primary" onclick="topupAgencyBalance(${a.id}, '${safeName}', ${Number(a.balanceCoins ?? 0)})">شحن رصيد</button>`}
        </div>
      </td>
    `;
    tbody.appendChild(tr);
  }
}

// شحن رصيد الوكالة: credits the charging agency's WALLET — the pot it sends
// coins to users from. Distinct from التارجت (a goal) and from approving a
// topup request (the agent asking for it). Adds to the balance, never replaces
// it, so entering 500000 twice leaves 1,000,000.
window.topupAgencyBalance = async function (id, name, current) {
  const currentText = Number(current ?? 0).toLocaleString("en-US");
  const input = prompt(
    `شحن رصيد وكالة ${name}\nالرصيد الحالي: ${currentText} كوينز\n\nأدخل المبلغ المراد إضافته:`,
    ""
  );
  if (input === null) return;

  const amount = Number(String(input).trim());
  if (!Number.isFinite(amount) || amount <= 0) {
    return showToast("❗ أدخل مبلغاً أكبر من صفر");
  }
  if (!confirm(`إضافة ${amount.toLocaleString("en-US")} كوينز إلى محفظة وكالة ${name}؟`)) return;

  try {
    const d = await apiFetch(`/admin-dashboard/agencies/${id}/topup`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ amount }),
    });
    const balance = Number(d?.data?.balanceCoins ?? 0).toLocaleString("en-US");
    showToast(`✓ تم الشحن — الرصيد الجديد: ${balance} كوينز`);
    await loadAgencies();
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

// تارجت الوكيل: the goal an AGENT is held to, set here by the platform admin.
// Progress against it is the agency's whole production (all its hosts' gift
// earnings combined) and is computed live by the API — this only sets the bar.
window.setAgencyTarget = async function (id, name, current) {
  const input = prompt(`تارجت وكالة ${name} (كوينز)\n0 = بدون تارجت`, String(current ?? 0));
  if (input === null) return;
  const targetCoins = Number(String(input).trim());
  if (!Number.isFinite(targetCoins) || targetCoins < 0) {
    return showToast("❗ أدخل رقماً صحيحاً (0 أو أكثر)");
  }
  try {
    await apiFetch(`/admin-dashboard/agencies/${id}/target`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ targetCoins }),
    });
    showToast("✓ تم تحديد التارجت");
    await loadAgencies();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to set target"));
  }
};

// Direct assign (#21): admin enters a user ID, picks HOSTING/CHARGING, no
// request/approval step. Separate from the self-service request flow above.
window.confirmAssignAgency = async function () {
  try {
    const userId = Number(document.getElementById("assignUserId").value);
    if (!userId) return showToast("❗ أدخل رقم المستخدم (ID)");
    const type = document.getElementById("assignAgencyType").value;
    const agencyName = document.getElementById("assignAgencyName").value.trim();

    await apiFetch("/admin-dashboard/agencies/assign", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ userId, type, agencyName: agencyName || undefined }),
    });

    showToast("✓ تم تعيين الوكالة");
    document.getElementById("assignUserId").value = "";
    document.getElementById("assignAgencyName").value = "";
    await loadAgencies();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to assign agency"));
  }
};

// Agency edit modal (name + nameLocked) — group 7
let editAgencyId = null;
window.openEditAgencyModal = function (agencyId, name, nameLocked) {
  editAgencyId = agencyId;
  document.getElementById("editAgencySub").textContent = `وكالة #${agencyId}`;
  document.getElementById("editAgencyName").value = name || "";
  document.getElementById("editAgencyNameLocked").checked = !!nameLocked;
  document.getElementById("editAgencyModal").classList.remove("hidden");
};
window.closeEditAgencyModal = function () {
  editAgencyId = null;
  document.getElementById("editAgencyModal").classList.add("hidden");
};
window.confirmEditAgency = async function () {
  try {
    if (!editAgencyId) return;
    const agencyName = document.getElementById("editAgencyName").value.trim();
    const nameLocked = document.getElementById("editAgencyNameLocked").checked;
    const body = { nameLocked };
    if (agencyName) body.agencyName = agencyName;
    await apiFetch(`/admin-dashboard/agencies/${editAgencyId}`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    showToast("✓ تم حفظ تعديلات الوكالة");
    closeEditAgencyModal();
    await loadAgencies();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to update agency"));
  }
};

// Charge history modal: who was charged, how many coins, by whom — group 7
window.showAgencyCharges = async function (agencyId, agencyName) {
  try {
    const d = await apiFetch(`/admin-dashboard/agencies/${agencyId}/charges?limit=100`);
    document.getElementById("agencyChargesSub").textContent = `وكالة ${agencyName} (#${agencyId})`;
    const tb = document.querySelector("#agencyChargesTable tbody");
    tb.innerHTML = "";
    const rows = d.data || [];
    if (!rows.length) {
      tb.innerHTML = '<tr><td colspan="4" class="cell-muted">لا توجد شحنات مسجلة</td></tr>';
    } else {
      rows.forEach((x) => {
        const rec = x.recipient
          ? `${escapeHtml(x.recipient.name || "")} <span class="cell-muted">#${x.recipient.displayId ?? x.recipient.id}</span>`
          : "—";
        const snd = x.sender
          ? `${escapeHtml(x.sender.name || "")} <span class="cell-muted">#${x.sender.displayId ?? x.sender.id}</span>`
          : '<span class="cell-muted">—</span>';
        const tr = document.createElement("tr");
        tr.innerHTML = `<td>${rec}</td><td><strong>${x.amountCoins}</strong></td><td>${snd}</td><td><span class="cell-muted">${fmtDate(x.createdAt)}</span></td>`;
        tb.appendChild(tr);
      });
    }
    const total = d.pagination?.total ?? rows.length;
    document.getElementById("agencyChargesMeta").textContent = `إجمالي العمليات: ${total}`;
    document.getElementById("agencyChargesModal").classList.remove("hidden");
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to load charges"));
  }
};
window.closeAgencyChargesModal = function () {
  document.getElementById("agencyChargesModal").classList.add("hidden");
};

// App owner can inspect any agency's members and remove anyone (except the owner).
window.showAgencyMembers = async function (agencyId, agencyName) {
  try {
    const d = await apiFetch(`/admin-dashboard/agencies/${agencyId}/members`);
    const members = d.data || [];
    const box = document.getElementById("agencyMembersBox");
    const title = document.getElementById("agencyMembersTitle");
    title.textContent = `أعضاء وكالة ${agencyName} (#${agencyId})`;
    if (!members.length) {
      box.innerHTML = '<p class="cell-muted" style="padding:10px">لا يوجد أعضاء</p>';
    } else {
      box.innerHTML = members.map(m => {
        const earned = Number(m.earnedCoins ?? 0);
        const goal = Number(m.targetGoalCoins ?? 0);
        const remaining = Number(m.remainingCoins ?? 0);
        // #24: show the member's target so the owner can hold them accountable.
        const targetLabel = goal > 0
          ? `<span class="cell-muted">🎯 ${earned} / ${goal}${remaining > 0 ? ` (متبقٍ ${remaining})` : " ✓"}</span>`
          : `<span class="cell-muted">🎯 ${earned}</span>`;
        // Group 8: dollar value of earnings + join date.
        const dollars = m.dollars != null ? `<span class="cell-muted">💵 $${Number(m.dollars).toFixed(2)}</span>` : "";
        const joined = m.joinedAt ? `<span class="cell-muted">📅 ${fmtDate(m.joinedAt)}</span>` : "";
        // #19: level/VIP alongside target, editable via the same manual-override modal used in the users tab.
        const level = Number(m.user?.level ?? 1);
        const xp = Number(m.user?.xp ?? 0);
        const vip = Number(m.user?.vipLevel ?? 0);
        const progressionLabel = `<span class="cell-muted">Lv.${level} · VIP${vip}</span>`;
        return `
        <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;padding:8px;border-bottom:1px solid var(--card-border);">
          <div>
            <strong>${escapeHtml(m.user?.name ?? "")}</strong>
            <span class="cell-muted">#${m.user?.displayId ?? m.userId}</span>
            <span class="cell-muted">— ${m.role === "OWNER" ? "وكيل" : "مضيف"}</span>
            <div style="margin-top:2px;display:flex;gap:10px;flex-wrap:wrap">${targetLabel} ${progressionLabel} ${dollars} ${joined}</div>
          </div>
          <div style="display:flex;gap:6px;flex-shrink:0">
            <button class="btn-outline" onclick="openProgressionModal(${Number(m.userId)}, ${level}, ${xp}, ${vip})">المستوى/VIP</button>
            <button class="btn-outline" onclick="adminAdjustMemberTarget(${m.id}, ${agencyId}, '${escapeHtml(agencyName)}', 1)">+ تارجيت</button>
            <button class="btn-outline" onclick="adminAdjustMemberTarget(${m.id}, ${agencyId}, '${escapeHtml(agencyName)}', -1)">- تارجيت</button>
            ${m.role === "OWNER" ? "" : `<button class="btn-bad" onclick="adminRemoveAgencyMember(${m.id}, ${agencyId}, '${escapeHtml(agencyName)}')">إزالة (بدون رسوم)</button>`}
          </div>
        </div>`;
      }).join("");
    }
    document.getElementById("agencyMembersModal").classList.remove("hidden");
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

// ------------------------------------------------------------
// B8 - "إضافة / خصم التارجيت" for one member.
//
// The dollar figure is NOT entered separately: a member's dollars are derived
// from their target through the تيرز التارجيت table, so moving the coins
// moves the dollars by construction and the two can never drift apart. That is
// the same proportional rule the client asked for on التبديل.
// ------------------------------------------------------------
window.adminAdjustMemberTarget = async function (memberId, agencyId, agencyName, sign) {
  const label = sign > 0 ? 'إضافة تارجيت' : 'خصم تارجيت';
  const raw = prompt(label + ' — الكمية بالكوينز:');
  if (raw == null) return;
  const amount = Math.floor(Number(raw));
  if (!Number.isFinite(amount) || amount <= 0) {
    showToast('❌ أدخل رقماً موجباً');
    return;
  }
  try {
    const d = await apiFetch(`/admin-dashboard/agency-members/${memberId}/target-adjust`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ amountCoins: sign * amount }),
    });
    const after = (d && d.data) || {};
    showToast(`✓ ${label}: ${amount} — التارجيت الآن ${after.earnedCoins ?? '?'} ($${Number(after.dollars ?? 0).toFixed(2)})`);
    await showAgencyMembers(agencyId, agencyName);
  } catch (e) {
    showToast('❌ ' + e.message);
  }
};

window.closeAgencyMembersModal = function () {
  document.getElementById("agencyMembersModal").classList.add("hidden");
};

window.adminRemoveAgencyMember = async function (memberId, agencyId, agencyName) {
  openConfirmModal("إزالة عضو", "سيتم إخراج هذا العضو من الوكالة. متابعة؟", async () => {
    try {
      await apiFetch(`/admin-dashboard/agency-members/${memberId}`, { method: "DELETE" });
      showToast("✓ تمت إزالة العضو");
      await showAgencyMembers(agencyId, agencyName);
    } catch (e) {
      showToast("❌ خطأ: " + e.message);
    }
  });
};

async function setAgencyStatus(id, status) {
  try {
    await apiFetch(`/admin-dashboard/charging-agencies/${id}/status`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ status }),
    });
    showToast(`✓ تم تحديث الوكالة #${id} → ${statusText(status)}`);
    await loadOverview();
    await loadAgencies();
  if (document.getElementById("section-advanced")) await loadAdvanced();
  } catch (e) {
    showToast("خطأ: " + e.message);
  }
}

window.toggleUserBan = async function(userId, shouldBan) {
  if (!shouldBan) {
    // Unban directly.
    await new Promise((resolve) => openConfirmModal("فك الحظر", "تأكيد فك الحظر عن المستخدم؟", async () => {
      await apiFetch(`/admin-dashboard/users/${userId}/ban`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ isBanned: false }),
      });
      resolve();
    }));
    showToast("✓ تم فك الحظر");
    await loadUsers();
    return;
  }
  // Ban: open modal to pick duration + reason.
  openBanModal(userId);
};

window.openBanModal = async function (userId) {
  selectedUserId = userId;
  document.getElementById("banReason").value = "";

  // Regular admins may only ban up to 3 days (#22) — hide the longer
  // options rather than let the request round-trip and 403.
  const isSuper = await ensureAdminRoleKnown();
  const sel = document.getElementById("banDuration");
  for (const opt of sel.options) {
    const longDuration = opt.value === "1m" || opt.value === "1y" || opt.value === "permanent";
    opt.disabled = longDuration && !isSuper;
  }
  document.getElementById("banDuration").value = isSuper ? "permanent" : "3d";

  document.getElementById("banModal").classList.remove("hidden");
};

window.closeBanModal = function () {
  selectedUserId = null;
  document.getElementById("banModal").classList.add("hidden");
};

window.confirmBan = async function () {
  try {
    if (!selectedUserId) return showToast("❗ اختر مستخدماً أولاً");
    const reason = document.getElementById("banReason").value.trim();
    const duration = document.getElementById("banDuration").value;
    if (!reason) return showToast("❗ سبب الحظر مطلوب");
    await apiFetch(`/admin-dashboard/users/${selectedUserId}/ban`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ isBanned: true, reason, duration }),
    });
    showToast("✓ تم حظر المستخدم");
    closeBanModal();
    await loadUsers();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to ban"));
  }
};

window.forceCloseRoom = async function(roomId) {
  const reason = prompt("سبب إغلاق الغرفة") || "Admin force close";
  await new Promise((resolve) => openConfirmModal("تأكيد إغلاق الغرفة", "هل تريد إغلاق الغرفة الآن؟", async () => {
    await apiFetch(`/admin-dashboard/rooms/${roomId}/force-close`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ reason }),
    });
    resolve();
  }));
  showToast("✓ تم إغلاق الغرفة");
  await loadRooms();
};

async function loadTransactions() {
  const userId = (document.getElementById("txUserId")?.value || "").trim();
  const type = (document.getElementById("txType")?.value || "").trim();
  const q = `?page=1&limit=30${userId ? `&userId=${encodeURIComponent(userId)}` : ""}${type ? `&type=${encodeURIComponent(type)}` : ""}`;
  const d = await apiFetchAny(['/admin-dashboard/transactions' + q, '/admin/transactions' + q]);
  const tb = document.querySelector('#transactionsTable tbody'); tb.innerHTML = '';
  const txRows = d.data || d.transactions || [];
  lastTransactionsRows = txRows;
  txRows.forEach((x) => {
    const tr = document.createElement('tr');
    tr.innerHTML = `<td>${x.id}</td><td>${escapeHtml(x.user?.name || x.userId)}</td><td>${escapeHtml(x.type || '')}</td><td>${escapeHtml(x.status || '')}</td><td>${escapeHtml(x.amountCoins || '')}</td><td>${fmtDate(x.createdAt)}</td>`;
    tb.appendChild(tr);
  });
}

async function loadTopups() {
  const d = await apiFetch('/admin-dashboard/topup-requests?status=pending');
  const tb = document.querySelector('#topupsTable tbody'); tb.innerHTML = '';
  lastTopupsRows = (d.data || []);
  (d.data || []).forEach((x) => {
    const tr = document.createElement('tr');
    tr.innerHTML = `<td>${x.id}</td><td>${escapeHtml(x.agency?.agencyName || '')}</td><td>${x.amount}</td><td>${escapeHtml(x.status)}</td><td><button class="btn-ok" onclick="reviewTopup(${x.id},'approved')">قبول</button> <button class="btn-bad" onclick="reviewTopup(${x.id},'rejected')">رفض</button></td>`;
    tb.appendChild(tr);
  });
}
window.reviewTopup = async (id, status) => { await apiFetch(`/admin-dashboard/topup-requests/${id}/review`, { method:'PATCH', headers:{'Content-Type':'application/json'}, body: JSON.stringify({status}) }); showToast('✓ تم مراجعة الطلب'); await loadTopups(); };

async function loadReports() {
  const d = await apiFetch('/admin-dashboard/reports?status=pending');
  const tb = document.querySelector('#reportsTable tbody'); tb.innerHTML = '';
  lastReportsRows = (d.data || []);
  (d.data || []).forEach((x) => {
    const tr = document.createElement('tr');
    tr.innerHTML = `<td>${x.id}</td><td>${escapeHtml(x.reporter?.name || '')}</td><td>${escapeHtml(x.reportedUser?.name || '')}</td><td>${escapeHtml(x.reason || '')}</td><td>${escapeHtml(x.status || '')}</td><td><button class="btn-ok" onclick="reviewReport(${x.id},'resolved')">حل</button> <button class="btn-bad" onclick="reviewReport(${x.id},'dismissed')">رفض</button></td>`;
    tb.appendChild(tr);
  });
}
window.reviewReport = async (id, status) => { await apiFetch(`/admin-dashboard/reports/${id}`, { method:'PATCH', headers:{'Content-Type':'application/json'}, body: JSON.stringify({status}) }); showToast('✓ تم تحديث التقرير'); await loadReports(); };

async function loadAnalytics() { const d = await apiFetch('/admin-dashboard/analytics'); document.getElementById('analyticsBox').textContent = JSON.stringify(d.data || d, null, 2); }
async function sendBroadcast() { const title=document.getElementById('broadcastTitle').value.trim(); const message=document.getElementById('broadcastMessage').value.trim(); await apiFetch('/admin-dashboard/broadcast',{method:'POST',headers:{'Content-Type':'application/json'}, body:JSON.stringify({title,message})}); showToast('✓ تم إرسال البث'); }

async function loadQuests() {
  const d = await apiFetch('/admin-dashboard/quests');
  const tb = document.querySelector('#questsTable tbody'); tb.innerHTML = '';
  (d.data || []).forEach((q)=>{ const tr=document.createElement('tr'); tr.innerHTML=`<td>${q.id}</td><td>${escapeHtml(q.name)}</td><td>${escapeHtml(q.metric)}</td><td>${q.target}</td><td>${q.rewardCoins}</td><td><button class='btn-bad' onclick="deleteQuest('${q.id}')">حذف</button></td>`; tb.appendChild(tr); });
}
window.deleteQuest = async (id) => { await new Promise((resolve) => openConfirmModal('تأكيد حذف المهمة', 'هل تريد حذف المهمة؟', async () => { await apiFetch(`/admin-dashboard/quests/${id}`,{method:'DELETE'}); resolve(); })); showToast('✓ تم حذف المهمة'); await loadQuests(); };
async function createQuest() { await apiFetch('/admin-dashboard/quests',{method:'POST',headers:{'Content-Type':'application/json'}, body: JSON.stringify({ name:document.getElementById('qName').value, description:document.getElementById('qName').value, metric:document.getElementById('qMetric').value, target:Number(document.getElementById('qTarget').value||0), rewardCoins:Number(document.getElementById('qReward').value||0) })}); showToast('✓ تم إضافة المهمة'); await loadQuests(); }

async function loadLeaderboard() {
  const type = document.getElementById('leaderboardType').value;
  const d = await apiFetch(`/admin-dashboard/leaderboard?type=${encodeURIComponent(type)}`);
  const tb = document.querySelector('#leaderboardTable tbody'); tb.innerHTML='';
  lastLeaderboardRows = (d.data || []);
  (d.data || []).forEach((x, i)=>{ const value = x.coinsBalance ?? x.coinsSpent ?? x.xp ?? x.total ?? ''; const name = x.name || x.user?.name || x.owner?.name || `#${x.id || x.senderId || ''}`; const tr=document.createElement('tr'); tr.innerHTML=`<td>${i+1}</td><td>${escapeHtml(name)}</td><td>${escapeHtml(value)}</td>`; tb.appendChild(tr); });
}


// ------------------------------------------------------------
// B9 - "أعلى المستويات": per-account counter reset.
//
// The client tests by gifting heavily and would otherwise sit at #1 forever,
// which discourages the real supporters. Resetting stamps a timestamp on the
// account; the board then counts only what it gifts AFTER that moment, so the
// account drops off and climbs back at whatever it genuinely earns. Nothing is
// deleted and the reset can be undone from the same button.
// ------------------------------------------------------------
async function loadTopSupporters() {
  const d = await apiFetch('/admin-dashboard/top-supporters?limit=50');
  const tb = document.querySelector('#topSupportersTable tbody');
  if (!tb) return;
  tb.innerHTML = '';
  (d.data || []).forEach((row) => {
    const u = row.user || {};
    const isReset = !!u.supportersResetAt;
    const tr = document.createElement('tr');
    tr.innerHTML =
      '<td>' + row.rank + '</td>' +
      '<td>' + escapeHtml(u.name || ('#' + (u.id || ''))) + '</td>' +
      '<td>' + escapeHtml(String(u.displayId ?? u.id ?? '')) + '</td>' +
      '<td>' + escapeHtml(String(row.coins ?? 0)) + '</td>' +
      '<td>' + (isReset ? 'مُصفّر منذ ' + fmtDate(u.supportersResetAt) : 'طبيعي') + '</td>' +
      '<td><button class="btn btn-outline" onclick="resetSupporterCounter(' + (u.id || 0) + ', ' + (isReset ? 'true' : 'false') + ')">' +
        (isReset ? 'إلغاء التصفير' : 'تصفير العداد') +
      '</button></td>';
    tb.appendChild(tr);
  });
}

async function resetSupporterCounter(userId, undo) {
  if (!userId) return;
  const msg = undo
    ? 'إرجاع كل سجل الدعم إلى القائمة؟'
    : 'تصفير عداد هذا الحساب؟ لن يُحذف أي سجل — سيُحتسب فقط ما يدعمه من الآن.';
  if (!confirm(msg)) return;
  await apiFetch('/admin-dashboard/users/' + userId + '/reset-supporter-counter', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ undo: !!undo }),
  });
  showToast(undo ? '✓ تم إلغاء التصفير' : '✓ تم تصفير العداد');
  await loadTopSupporters();
}
window.resetSupporterCounter = resetSupporterCounter;

async function loadAdvanced() { await Promise.all([loadTransactions(), loadTopups(), loadReports(), loadAnalytics(), loadQuests(), loadLeaderboard()]); }

// --- PRODUCTS (group 9: App Store + Private Store) ---
const PRODUCT_TYPE_LABELS = {
  ENTRANCE_EFFECT: "مركبة",
  ENTRANCE_BANNER: "مدخل",
  FRAME: "إطار",
  PROFILE_FRAME: "إطار",
  BADGE: "شارة",
  CHAT_BUBBLE: "فقاعة دردشة",
  background: "خلفية",
  ROOM_THEME: "خلفية",
};

function renderProductRow(p, isPrivate) {
  const isVideo = /\.(mp4|webm|mov)(\?|$)/i.test(p.file_url || "");
  const preview = isVideo
    ? `<a class="td-link" href="${p.file_url}" target="_blank">▶ تشغيل</a>`
    : p.file_url
      ? `<img loading="lazy" decoding="async" src="${p.file_url}" width="44" height="44" style="border-radius:8px;object-fit:cover;" />`
      : "—";
  const safeName = escapeHtml(p.name || "").replace(/'/g, "\\'");
  const moveBtn = isPrivate
    ? `<button class="btn-ghost-sm" onclick="setProductPrivacy('${p.id}', false)">نقل للتطبيق</button>`
    : `<button class="btn-ghost-sm" onclick="setProductPrivacy('${p.id}', true)">نقل للخاص</button>`;
  const tr = document.createElement("tr");
  tr.innerHTML = `
    <td><span class="cell-id">${p.id}</span></td>
    <td>${escapeHtml(p.name)}${p.grant_to_all ? ' <span class="cell-muted">• لجميع المستخدمين</span>' : ''}</td>
    <td><span class="cell-muted">${PRODUCT_TYPE_LABELS[p.type] || p.type}</span></td>
    <td><strong>${p.price_coins}</strong></td>
    <td>${p.duration_days ? `${p.duration_days} يوم` : '<span class="cell-muted">أبدي</span>'}</td>
    <td>${preview}</td>
    <td>
      <div class="td-actions">
        <button class="btn-ok" onclick="openGrantItemModal('${p.id}', '${safeName}')">منح</button>
        <button class="btn-bad" onclick="revokeAllGrants('${p.id}')">سحب من الكل</button>
        <button class="btn-ghost-sm" onclick="openEditProductModal('${p.id}')">تعديل</button>
        ${moveBtn}
        <button class="btn-bad" onclick="deleteProduct('${p.id}')">حذف</button>
      </div>
    </td>
  `;
  return tr;
}

window.loadProducts = async function () {
  try {
    // Dashboard list includes private-store items; fall back to the public
    // endpoint if the backend hasn't been redeployed yet.
    const d = await apiFetchAny(["/admin-products/products", "/store/products"]);
    const appBody = document.querySelector("#productsTable tbody");
    const privBody = document.querySelector("#privateProductsTable tbody");
    appBody.innerHTML = "";
    if (privBody) privBody.innerHTML = "";

    const rows = d.data || d.products || [];
    // Kept so the edit modal opens pre-filled without a second round-trip.
    lastProductsById = {};
    for (const p of rows) lastProductsById[p.id] = p;
    for (const p of rows) {
      if (p.is_private && privBody) {
        privBody.appendChild(renderProductRow(p, true));
      } else {
        appBody.appendChild(renderProductRow(p, false));
      }
    }
    if (privBody && !privBody.children.length) {
      privBody.innerHTML = '<tr><td colspan="7" class="cell-muted">لا توجد منتجات خاصة</td></tr>';
    }
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

window.setProductPrivacy = async function (id, isPrivate) {
  try {
    await apiFetch("/admin-products/products/" + id, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ is_private: isPrivate }),
    });
    showToast(isPrivate ? "✓ نُقل إلى المتجر الخاص" : "✓ نُقل إلى متجر التطبيق");
    await loadProducts();
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

// Grant an item — either to one user by 6-digit display ID, or to everyone.
// The term always comes from the product itself (المدة المحددة في اللوحة).
let grantItemId = null;
let grantScope = "user";
let lastProductsById = {};

function durationLabel(p) {
  return p && p.duration_days ? `${p.duration_days} يوم` : "أبدي";
}

window.setGrantScope = function (scope) {
  grantScope = scope === "all" ? "all" : "user";
  const allBtn = document.getElementById("grantScopeAllBtn");
  const userBtn = document.getElementById("grantScopeUserBtn");
  const isAll = grantScope === "all";
  if (allBtn) allBtn.className = isAll ? "btn btn-primary" : "btn btn-outline";
  if (userBtn) userBtn.className = isAll ? "btn btn-outline" : "btn btn-primary";
  const box = document.getElementById("grantUserBox");
  if (box) box.style.display = isAll ? "none" : "";
  const hint = document.getElementById("grantScopeHint");
  const p = lastProductsById[grantItemId];
  if (hint) {
    hint.textContent = isAll
      ? `سيُمنح لكل مستخدمي البرنامج بمدة ${durationLabel(p)}، وكل من يسجّل لاحقاً يستلمه تلقائياً.`
      : `سيُمنح للمستخدم المحدد بمدة ${durationLabel(p)}.`;
  }
};

window.openGrantItemModal = function (itemId, itemName) {
  grantItemId = itemId;
  document.getElementById("grantItemSub").textContent = itemName || "";
  document.getElementById("grantDisplayId").value = "";
  setGrantScope("user");
  document.getElementById("grantItemModal").classList.remove("hidden");
};
window.closeGrantItemModal = function () {
  grantItemId = null;
  document.getElementById("grantItemModal").classList.add("hidden");
};
window.confirmGrantItem = async function () {
  try {
    if (!grantItemId) return;
    const body = { itemId: grantItemId, scope: grantScope };
    if (grantScope === "all") {
      if (!confirm("منح هذا المنتج لجميع مستخدمي البرنامج؟")) return;
    } else {
      const displayId = Number(document.getElementById("grantDisplayId").value);
      if (!displayId) return showToast("❗ أدخل Display ID صحيحاً");
      body.displayId = displayId;
    }
    const d = await apiFetch("/admin-products/grant", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    showToast(`✓ ${d.message || "تم منح المنتج"} ${d.user?.name ? "— " + d.user.name : ""}`);
    closeGrantItemModal();
    await loadProducts();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to grant item"));
  }
};

// Edit a product — mainly the term in days, since items uploaded before
// durations existed have none.
let editProductId = null;
window.openEditProductModal = function (itemId) {
  const p = lastProductsById[itemId];
  // Without the cached row the form would open blank and a save would wipe the
  // name and zero the price. Reload instead of showing an empty form.
  if (!p) {
    showToast("❗ أعد تحميل قائمة المنتجات ثم حاول مرة أخرى");
    return;
  }
  editProductId = itemId;
  document.getElementById("editProductSub").textContent = p ? p.name : "";
  document.getElementById("editProductName").value = p?.name ?? "";
  document.getElementById("editProductPrice").value = p?.price_coins ?? 0;
  document.getElementById("editProductDuration").value = p?.duration_days ?? "";
  document.getElementById("editProductModal").classList.remove("hidden");
};
window.closeEditProductModal = function () {
  editProductId = null;
  document.getElementById("editProductModal").classList.add("hidden");
};
window.setEditProductDuration = function (days) {
  document.getElementById("editProductDuration").value = days ? String(days) : "";
};
window.confirmEditProduct = async function () {
  try {
    if (!editProductId) return;
    const name = document.getElementById("editProductName").value.trim();
    const price = document.getElementById("editProductPrice").value;
    const duration = document.getElementById("editProductDuration").value;
    await apiFetch("/admin-products/products/" + editProductId, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        name,
        price_coins: price,
        // فارغ أو 0 = أبدي
        duration_days: String(duration).trim() === "" ? 0 : Number(duration),
      }),
    });
    showToast("✓ تم تحديث المنتج");
    closeEditProductModal();
    await loadProducts();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to update product"));
  }
};

window.deleteProduct = async function (id) {
  if (!confirm("هل أنت متأكد من حذف المنتج؟")) return;
  try {
    // D4 — must be the cascade-safe route. /admin/products deletes the Item row
    // directly, and user_items.itemId has no onDelete, so any product a user
    // owns throws and the row never disappears from the dashboard.
    await apiFetch("/admin-products/products/" + id, {
      method: "DELETE",
    });
    showToast("✓ تم حذف المنتج");
    await loadProducts();
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

// Duration chips: one tap fills the day box and clears أبدي.
window.setProductDuration = function (days) {
  const box = document.getElementById("p_duration");
  const perm = document.getElementById("p_permanent");
  if (box) box.value = days;
  if (perm) perm.checked = false;
  if (box) box.disabled = false;
};

// أبدي and a day count are mutually exclusive — ticking أبدي empties the box.
window.togglePermanent = function () {
  const box = document.getElementById("p_duration");
  const perm = document.getElementById("p_permanent");
  if (!box || !perm) return;
  box.disabled = perm.checked;
  if (perm.checked) box.value = "";
};

// ============================================================
// المربع الفارغ بالداخل (inner box) — where a decorated product lets the app
// draw. Sent to the API as fractions (0..0.49 per side); the dashboard takes
// them as percentages because that is what a human can eyeball off the artwork.
// ============================================================

/** Types whose artwork encloses app-drawn content and therefore needs a box. */
const INNER_BOX_TYPES = new Set([
  "chat_bubble", "entrance", "avatar_frame", "frame", "chat_top_banner", "profile_decor",
]);

function innerBoxSide(id) {
  const raw = document.getElementById(id)?.value;
  if (raw === undefined || String(raw).trim() === "") return 0;
  const pct = Number(raw);
  if (!Number.isFinite(pct) || pct <= 0) return 0;
  return Math.min(0.49, pct / 100);
}

/** null when nothing was entered, so the app keeps its built-in defaults. */
function readInnerBoxMeta() {
  const insets = {
    l: innerBoxSide("p_inset_l"),
    t: innerBoxSide("p_inset_t"),
    r: innerBoxSide("p_inset_r"),
    b: innerBoxSide("p_inset_b"),
  };
  if (!insets.l && !insets.t && !insets.r && !insets.b) return null;
  // The same box doubles as the 9-slice centre: everything outside it is
  // decoration and must never be stretched.
  return { insets, slice: insets };
}

/** Show the editor only for types that actually enclose content. */
window.syncInnerBoxEditor = function () {
  const type = document.getElementById("p_type")?.value;
  const box = document.getElementById("innerBoxEditor");
  if (box) box.style.display = INNER_BOX_TYPES.has(type) ? "flex" : "none";
};

/** Draws the configured box over the chosen file so it can be eyeballed. */
window.previewInnerBox = function () {
  const file = document.getElementById("p_file")?.files?.[0];
  const wrap = document.getElementById("innerBoxPreview");
  const img = document.getElementById("innerBoxImg");
  const rect = document.getElementById("innerBoxRect");
  if (!file || !file.type.startsWith("image/")) {
    return showToast("❗ اختر صورة أولاً لمعاينة المربع");
  }
  img.src = URL.createObjectURL(file);
  wrap.style.display = "block";
  const meta = readInnerBoxMeta() || { insets: { l: 0, t: 0, r: 0, b: 0 } };
  rect.style.left   = (meta.insets.l * 100) + "%";
  rect.style.top    = (meta.insets.t * 100) + "%";
  rect.style.right  = (meta.insets.r * 100) + "%";
  rect.style.bottom = (meta.insets.b * 100) + "%";
};

document.addEventListener("DOMContentLoaded", () => {
  document.getElementById("p_type")?.addEventListener("change", window.syncInnerBoxEditor);
  window.syncInnerBoxEditor();
});

window.addProduct = async function () {
  try {
    const fileInput = document.getElementById("p_file");
    const file = fileInput.files[0];
    if (!file) return showToast("❗ اختر ملفاً أولاً");

    const permanent = document.getElementById("p_permanent")?.checked;
    const durationDays = document.getElementById("p_duration")?.value;
    if (!permanent && !durationDays) {
      return showToast("❗ حدد مدة المنتج بالأيام أو اختر أبدي");
    }

    const formData = new FormData();
    formData.append("name",        document.getElementById("p_name").value);
    formData.append("type",        document.getElementById("p_type").value);
    formData.append("price_coins", document.getElementById("p_price").value);
    formData.append("is_private",  document.getElementById("p_private")?.checked ? "true" : "false");
    formData.append("is_permanent", permanent ? "true" : "false");
    formData.append("duration_days", permanent ? "" : String(durationDays || ""));
    const layoutMeta = readInnerBoxMeta();
    if (layoutMeta) formData.append("meta", JSON.stringify(layoutMeta));
    formData.append("file", file);

    await apiFetch("/admin-products/products", {
      method: "POST",
      body: formData,
    });

    showToast("✓ تم رفع المنتج");
    await loadProducts();
  } catch (e) {
    showToast("❌ " + e.message);
  }
};

// D3 — the gift lists. GiftCategory has had full CRUD since the lists shipped,
// but this dashboard never read it: every gift was forced into 'admin' and
// there was no way to move one afterwards, so the app showed eleven tabs with
// everything piled into one of them.
let _giftCategories = [];

async function loadGiftCategories() {
  try {
    const d = await apiFetchAny(["/admin/gifts/categories", "/admin-dashboard/gifts/categories"]);
    _giftCategories = d?.data || d?.categories || [];
  } catch (e) {
    // A dashboard that cannot list the lists must still be able to edit a
    // gift — it just falls back to the default list.
    console.warn("gift categories unavailable:", e);
    _giftCategories = [];
  }
  return _giftCategories;
}

function giftCategoryLabel(key) {
  if (!key) return "—";
  const hit = _giftCategories.find((c) => c.key === key);
  return hit ? (hit.nameAr || hit.name || hit.key) : key;
}

function fillGiftCategorySelect(selected) {
  const sel = document.getElementById("gift_category");
  if (!sel) return;
  const options = _giftCategories.length
    ? _giftCategories
    : [{ key: "admin", nameAr: "عام" }];
  sel.innerHTML = options
    .map((c) => `<option value="${escapeHtml(c.key)}">${escapeHtml(c.nameAr || c.name || c.key)}</option>`)
    .join("");
  if (selected && !options.some((c) => c.key === selected)) {
    // A gift sitting in a list that was since deleted keeps its value visible
    // rather than being silently moved by opening the dialog.
    sel.insertAdjacentHTML(
      "afterbegin",
      `<option value="${escapeHtml(selected)}">${escapeHtml(selected)} (قائمة محذوفة)</option>`,
    );
  }
  sel.value = selected || "admin";
}

window.loadGifts = async function () {
  await loadGiftCategories();
  const d = await apiFetchAny(["/admin-dashboard/gifts", "/admin/gifts"]);
  const rows = d.data || d.gifts || [];
  const tbody = document.querySelector("#giftsTable tbody");
  tbody.innerHTML = "";
  rows.forEach((g) => {
    const tr = document.createElement("tr");
    // Gift ids are cuid strings — they must be quoted in the onclick handlers,
    // and the API fields are iconUrl/coinCost (not imageUrl/coinsValue).
    tr.innerHTML = `
      <td>${g.id}</td>
      <td>${escapeHtml(g.nameAr || g.name)}${g.cpEligible ? ' <span title="تحتسب ضمن CP">⚡CP</span>' : ''}</td>
      <td>${
        normalizeGiftImageUrl(g.iconUrl)
          ? `<img loading="lazy" decoding="async" src="${normalizeGiftImageUrl(g.iconUrl)}" width="44" height="44" style="border-radius:8px;object-fit:cover;" />`
          : '<span class="cell-muted">—</span>'
      }</td>
      <td><span class="cell-muted">${escapeHtml(giftCategoryLabel(g.category))}</span></td>
      <td>${g.coinCost ?? 0}</td>
      <td>${g.sortOrder ?? 0}</td>
      <td>${g.isActive ? "✅" : "⛔"}</td>
      <td>
        <button class="btn btn-outline" onclick="openGiftModal('${g.id}')">تعديل</button>
        <button class="btn-bad" onclick="removeGift('${g.id}')">حذف</button>
      </td>
    `;
    tbody.appendChild(tr);
  });
};

window.uploadGiftImage = async function () {
  const fileInput = document.getElementById("gift_imageFile");
  const file = fileInput?.files?.[0];
  if (!file) return showToast("اختر صورة من الجهاز أولاً");

  const formData = new FormData();
  formData.append("image", file);

  const d = await apiFetch("/upload/image", {
    method: "POST",
    body: formData,
  });

  const imageUrl = d?.url || d?.imageUrl;
  if (!imageUrl) throw new Error("لم يتم إرجاع رابط الصورة");

  document.getElementById("gift_imageUrl").value = imageUrl;
  const preview = document.getElementById("giftImagePreview");
  preview.src = imageUrl;
  preview.style.display = "block";
  showToast("✓ تم رفع صورة الهدية");
};

let giftVideoRendition = null;

window.uploadGiftVideo = async function () {
  const fileInput = document.getElementById("gift_videoFile");
  const file = fileInput?.files?.[0];
  if (!file) return showToast("اختر ملف فيديو من الجهاز أولاً");

  const formData = new FormData();
  formData.append("video", file);

  const d = await apiFetch("/upload/video", { method: "POST", body: formData });
  const videoUrl = d?.url || d?.imageUrl;
  if (!videoUrl) throw new Error("لم يتم إرجاع رابط الفيديو");

  giftVideoRendition = { animationUrl: videoUrl, videoFallbackUrl: d.videoFallbackUrl, videoMeta: d.videoMeta, hasSound: d.hasSound };
  document.getElementById("gift_animationUrl").value = videoUrl;
  // The server probes the clip; store its real length so the app plays the whole
  // video instead of cutting it at the 3 ثانية default.
  if (d?.durationMs) document.getElementById("gift_animationMs").value = String(d.durationMs);
  document.getElementById("gift_videoHasAlpha").value = d?.hasAlpha ? "1" : "0";

  const info = document.getElementById("giftVideoInfo");
  if (info) {
    const secs = d?.durationMs ? (d.durationMs / 1000).toFixed(1) : "?";
    info.textContent = `🎬 فيديو: ${secs} ث · ${d?.resolution || ""}${d?.hasAlpha ? " · خلفية شفافة" : ""}`;
    info.style.display = "block";
  }
  showToast("✓ تم رفع فيديو الهدية");
};

window.openGiftModal = async function (id = null) {
  giftVideoRendition = null;
  if (!_giftCategories.length) await loadGiftCategories();
  const modal = document.getElementById('giftModal');
  const title = document.getElementById('giftModalTitle');
  const form = document.getElementById('giftForm');
  const idInput = document.getElementById('gift_id');

  form.reset();
  idInput.value = '';
  title.textContent = id ? 'تعديل هدية' : 'إضافة هدية';

  if (id) {
    const d = await apiFetchAny(['/admin-dashboard/gifts', '/admin/gifts']);
    const gift = (d.data || d.gifts || []).find((g) => String(g.id) === String(id));
    if (!gift) throw new Error('الهدية غير موجودة');
    idInput.value = String(gift.id);
    document.getElementById('gift_nameAr').value = gift.nameAr || gift.name || '';
    document.getElementById('gift_imageUrl').value = gift.iconUrl || '';
    document.getElementById('gift_animationUrl').value = gift.animationUrl || '';
    giftVideoRendition = { animationUrl: gift.animationUrl, videoFallbackUrl: gift.videoFallbackUrl, videoMeta: gift.videoMeta, hasSound: gift.hasSound };
    document.getElementById('gift_animationMs').value = gift.animationMs ?? '';
    document.getElementById('gift_videoHasAlpha').value = gift.videoHasAlpha ? '1' : '0';
    const fx = document.getElementById('gift_effectType'); if (fx) fx.value = gift.effectType === 'fullscreen' ? 'fullscreen' : '';
    const info = document.getElementById('giftVideoInfo');
    if (info) {
      if (gift.animationUrl) {
        info.textContent = `🎬 فيديو مرفوع · ${((gift.animationMs ?? 3000) / 1000).toFixed(1)} ث`;
        info.style.display = 'block';
      } else {
        info.style.display = 'none';
      }
    }
    document.getElementById('gift_coinsValue').value = gift.coinCost ?? 0;
    document.getElementById('gift_sortOrder').value = gift.sortOrder ?? 0;
    document.getElementById('gift_isActive').checked = Boolean(gift.isActive);
    document.getElementById('gift_cpEligible').checked = Boolean(gift.cpEligible);
    document.getElementById('gift_tier').value = gift.tier || 'SMALL';
    fillGiftCategorySelect(gift.category || 'admin');
    const preview = document.getElementById("giftImagePreview");
    const safeGiftImage = normalizeGiftImageUrl(gift.iconUrl);
    if (safeGiftImage) {
      preview.src = safeGiftImage;
      preview.style.display = "block";
    } else {
      preview.style.display = "none";
    }
  } else {
    document.getElementById('gift_isActive').checked = true;
    document.getElementById('gift_cpEligible').checked = false;
    fillGiftCategorySelect('admin');
    document.getElementById("giftImagePreview").style.display = "none";
    const info = document.getElementById('giftVideoInfo');
    if (info) info.style.display = 'none';
  }
  document.getElementById("gift_imageFile").value = "";
  document.getElementById("gift_videoFile").value = "";

  modal.classList.remove('hidden');
};

window.closeGiftModal = function () {
  document.getElementById('giftModal').classList.add('hidden');
};

window.saveGift = async function () {
  const id = document.getElementById('gift_id').value.trim();
  const coinsValue = Number(document.getElementById('gift_coinsValue').value || 0);
  // #14-16: tier and sortOrder are no longer admin-picked — derive a sensible
  // default from the coin value so the simple form stays just image/video/coins.
  const tierField = document.getElementById('gift_tier').value;
  const autoTier = coinsValue >= 5000 ? 'LEGENDARY' : coinsValue >= 1000 ? 'LARGE' : coinsValue >= 200 ? 'MEDIUM' : 'SMALL';
  // Server field names: iconUrl + coinCost (the old imageUrl/coinsValue names
  // were silently rejected by the API — gifts could never be saved).
  const payload = {
    nameAr: document.getElementById('gift_nameAr').value.trim(),
    iconUrl: document.getElementById('gift_imageUrl').value.trim(),
    animationUrl: document.getElementById('gift_animationUrl').value.trim() || null,
    coinCost: coinsValue,
    sortOrder: Number(document.getElementById('gift_sortOrder').value || 0),
    isActive: document.getElementById('gift_isActive').checked,
    cpEligible: document.getElementById('gift_cpEligible').checked,
    tier: tierField || autoTier,
    // D3 — which list the gift belongs to; sending it on PATCH is the "move"
    // the client asked for.
    category: document.getElementById('gift_category')?.value || 'admin',
  };
  // Video gifts play their clip on send; image gifts use the flying-image animation.
  payload.format = payload.animationUrl ? 'VIDEO' : 'SVG_CSS';
  if (giftVideoRendition?.animationUrl === payload.animationUrl) Object.assign(payload, giftVideoRendition);
  else { payload.videoFallbackUrl = null; payload.videoMeta = null; }
  const fxSel = document.getElementById('gift_effectType');
  if (fxSel) payload.effectType = fxSel.value === 'fullscreen' ? 'fullscreen' : 'flight';

  if (payload.animationUrl) {
    const ms = Number(document.getElementById('gift_animationMs').value || 0);
    if (ms > 0) payload.animationMs = ms;
    payload.videoHasAlpha = document.getElementById('gift_videoHasAlpha').value === '1';
  }

  if (!payload.nameAr || !payload.iconUrl || payload.coinCost <= 0) {
    return showToast('❗ الاسم والصورة والقيمة بالكوينز مطلوبة');
  }

  if (id) {
    await apiFetchAny([`/admin-dashboard/gifts/${id}`, `/admin/gifts/${id}`], {
      method: 'PATCH',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
    });
    showToast('✓ تم تعديل الهدية');
  } else {
    await apiFetchAny(['/admin-dashboard/gifts', '/admin/gifts'], {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
    });
    showToast('✓ تم إضافة الهدية');
  }

  closeGiftModal();
  await loadGifts();
};

window.removeGift = async function (id) {
  await apiFetchAny([`/admin-dashboard/gifts/${id}`, `/admin/gifts/${id}`], { method: 'DELETE' });
  showToast('✓ تم حذف الهدية');
  await loadGifts();
};
// File input type switching
const typeSelect   = document.getElementById("p_type");
const fileLabelText = document.getElementById("fileLabelText");
const p_fileInput  = document.getElementById("p_file");

// Only "مركبة (تأثير الدخول)" (seat_effect / ENTRANCE_EFFECT) is actually a
// video asset. Every other type — entrance banner, frame, badge, chat bubble,
// room background — is a static image; they were incorrectly forced to
// accept=video/* here, which made it impossible to pick an image file for
// them even though the backend already validates them as images.
typeSelect.addEventListener("change", () => {
  if (typeSelect.value === "seat_effect") {
    p_fileInput.accept        = "video/*";
    fileLabelText.textContent = "اختر ملف الفيديو";
  } else {
    p_fileInput.accept        = "image/*";
    fileLabelText.textContent = "اختر صورة";
  }
});

// Click file label triggers file input
document.getElementById("fileLabel").addEventListener("click", () => {
  p_fileInput.click();
});

p_fileInput.addEventListener("change", () => {
  const name = p_fileInput.files[0]?.name;
  if (name) fileLabelText.textContent = name;
});

// ============================================================
// COINS MODAL
// ============================================================
let selectedUserId = null;

let coinsMode = 'add';

function genderLabel(g) {
  const v = String(g || '').toLowerCase();
  if (v === 'male') return 'ذكر';
  if (v === 'female') return 'أنثى';
  if (v === 'other') return 'آخر';
  return '—';
}

window.openCoinsModal = function (userId, mode = 'add') {
  selectedUserId = userId;
  coinsMode = mode === 'remove' ? 'remove' : 'add';
  document.getElementById("coinsAmount").value = "";
  const titleEl = document.getElementById("coinsModalTitle");
  if (titleEl) titleEl.textContent = coinsMode === 'remove' ? "خصم كوينز" : "إضافة كوينز";
  document.getElementById("coinsModal").classList.remove("hidden");
};

window.closeCoinsModal = function () {
  selectedUserId = null;
  document.getElementById("coinsModal").classList.add("hidden");
};

window.confirmAddCoins = async function () {
  try {
    const amount = Number(document.getElementById("coinsAmount").value);
    if (!selectedUserId) return showToast("❗ اختر مستخدماً أولاً");
    if (!Number.isFinite(amount) || amount <= 0) return showToast("❗ أدخل رقماً صحيحاً");

    const action = coinsMode === 'remove' ? 'remove' : 'add';
    await apiFetchAny([
      `/admin/users/${selectedUserId}/coins/${action}`,
      `/api/v1/admin/users/${selectedUserId}/coins/${action}`,
    ], "POST", { amount });

    showToast(action === 'remove' ? "✓ تم خصم الكوينز بنجاح" : "✓ تم إضافة الكوينز بنجاح");
    closeCoinsModal();
    await loadUsers();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to update coins"));
  }
};

// --- Target tiers (coins <-> dollars) ---
window.loadTargetTiers = async function () {
  try {
    const d = await apiFetch('/admin-dashboard/target-tiers');
    const tb = document.querySelector('#targetTiersTable tbody');
    if (!tb) return;
    tb.innerHTML = '';
    (d.data || []).forEach((t) => {
      const tr = document.createElement('tr');
      tr.innerHTML = `
        <td>${t.id}</td>
        <td>${escapeHtml(String(t.coins))}</td>
        <td>$${escapeHtml(String(t.dollars))}</td>
        <td><div class="td-actions">
          <button class="btn-outline" onclick="editTargetTier(${t.id}, ${t.coins}, ${t.dollars})">تعديل</button>
          <button class="btn-bad" onclick="deleteTargetTier(${t.id})">حذف</button>
        </div></td>`;
      tb.appendChild(tr);
    });
  } catch (e) { showToast('❌ ' + (e?.message || 'فشل التحميل')); }
};

window.addTargetTier = async function () {
  try {
    const coins = Number(document.getElementById('tierCoins').value);
    const dollars = Number(document.getElementById('tierDollars').value);
    if (!Number.isFinite(coins) || coins <= 0) return showToast('❗ عدد كوينز صحيح مطلوب');
    if (!Number.isFinite(dollars) || dollars < 0) return showToast('❗ قيمة دولار صحيحة مطلوبة');
    await apiFetch('/admin-dashboard/target-tiers', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ coins, dollars }) });
    document.getElementById('tierCoins').value = '';
    document.getElementById('tierDollars').value = '';
    showToast('✓ تم إضافة التارجت');
    await loadTargetTiers();
  } catch (e) { showToast('❌ ' + (e?.message || 'فشل')); }
};

window.editTargetTier = async function (id, coins, dollars) {
  const newCoins = prompt('عدد الكوينز', coins);
  if (newCoins === null) return;

  // Raising or lowering the coins now moves the dollar figure with it, at this
  // tier's own rate, instead of leaving the admin to recompute it by hand.
  // Still editable — the suggestion is pre-filled, not forced.
  const rate = Number(coins) > 0 ? Number(dollars) / Number(coins) : 0;
  const suggested =
    rate > 0 && Number(newCoins) > 0
      ? Math.round(Number(newCoins) * rate * 100) / 100
      : dollars;

  const newDollars = prompt('الدولار (محسوب تلقائياً — يمكن تعديله)', suggested);
  if (newDollars === null) return;
  try {
    await apiFetch(`/admin-dashboard/target-tiers/${id}`, { method: 'PATCH', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ coins: Number(newCoins), dollars: Number(newDollars) }) });
    showToast('✓ تم التعديل');
    await loadTargetTiers();
  } catch (e) { showToast('❌ ' + (e?.message || 'فشل')); }
};

window.deleteTargetTier = async function (id) {
  await new Promise((resolve) => openConfirmModal('حذف التارجت', 'تأكيد حذف هذا التارجت؟', async () => {
    await apiFetch(`/admin-dashboard/target-tiers/${id}`, { method: 'DELETE' });
    resolve();
  }));
  showToast('✓ تم الحذف');
  await loadTargetTiers();
};

// --- بيع/تبديل التارجيت: platform-wide freeze + per-account blocks ---
window.loadTargetSellPolicy = async function () {
  const statusEl = document.getElementById('targetSellStatus');
  try {
    const d = await apiFetch('/admin-dashboard/target-sell-policy');
    const blocked = !!(d.data && d.data.globallyBlocked);

    if (statusEl) {
      statusEl.textContent = blocked ? 'ممنوع — البيع والتبديل متوقفان' : 'مسموح — البيع والتبديل مفتوحان';
      statusEl.className = blocked ? 'badge badge-rejected' : 'badge badge-approved';
    }
    // Grey out the button for the state you are already in.
    const bBlock = document.getElementById('btnBlockTargetSell');
    const bUnblock = document.getElementById('btnUnblockTargetSell');
    if (bBlock) bBlock.disabled = blocked;
    if (bUnblock) bUnblock.disabled = !blocked;

    const tb = document.querySelector('#targetLocksTable tbody');
    if (tb) {
      tb.innerHTML = '';
      ((d.data && d.data.blockedUsers) || []).forEach((u) => {
        const tr = document.createElement('tr');
        tr.innerHTML = `
          <td>${u.id}</td>
          <td>${escapeHtml(u.name || '')}</td>
          <td>${escapeHtml(String(u.displayId ?? '—'))}</td>
          <td><div class="td-actions">
            <button class="btn-outline" onclick="unlockUserTarget(${u.id})">فك المنع</button>
          </div></td>`;
        tb.appendChild(tr);
      });
    }
  } catch (e) {
    if (statusEl) {
      statusEl.textContent = 'تعذر التحميل';
      statusEl.className = 'badge badge-pending';
    }
    showToast('❌ ' + (e?.message || 'فشل تحميل حالة التارجيت'));
  }
};

window.setTargetSellPolicy = async function (blocked) {
  const title = blocked ? 'منع بيع وتبديل التارجيت' : 'فك المنع';
  const text = blocked
    ? 'سيتوقف بيع واستبدال التارجيت لكل المستخدمين حتى تقوم بفك المنع. متابعة؟'
    : 'سيُسمح لكل المستخدمين ببيع واستبدال التارجيت مرة أخرى. متابعة؟';

  await new Promise((resolve) => openConfirmModal(title, text, async () => {
    await apiFetch('/admin-dashboard/target-sell-policy', 'PATCH', { blocked });
    resolve();
  }));

  showToast(blocked ? '✓ تم منع بيع وتبديل التارجيت' : '✓ تم فك المنع');
  await loadTargetSellPolicy();
};

window.setUserTargetLock = async function (blocked) {
  try {
    const input = document.getElementById('targetLockUserId');
    const id = Number(input && input.value);
    if (!Number.isFinite(id) || id <= 0) return showToast('❗ أدخل رقم مستخدم صحيح');

    // The typed number is the ID shown on the profile (displayId); the server
    // resolves it. Name the account back so a typo is obvious instead of
    // silently blocking nobody.
    const r = await apiFetch(`/admin-dashboard/users/${id}/target-lock`, 'PATCH', { blocked });
    if (input) input.value = '';
    const who = r && r.data ? `${r.data.name || ''} #${r.data.displayId ?? r.data.userId}`.trim() : '';
    showToast((blocked ? '✓ تم منع الحساب ' : '✓ تم فك منع الحساب ') + who);
    await loadTargetSellPolicy();
  } catch (e) {
    showToast('❌ ' + (e?.message || 'فشل'));
  }
};

window.unlockUserTarget = async function (id) {
  try {
    // `by=id`: this comes from the blocked list, which carries the real row id —
    // no displayId guessing.
    await apiFetch(`/admin-dashboard/users/${id}/target-lock?by=id`, 'PATCH', { blocked: false });
    showToast('✓ تم فك منع الحساب');
    await loadTargetSellPolicy();
  } catch (e) {
    showToast('❌ ' + (e?.message || 'فشل'));
  }
};

// --- تجميد الكوينزات: platform-wide freeze + per-account freezes ---
window.loadCoinFreeze = async function () {
  const statusEl = document.getElementById('coinFreezeStatus');
  try {
    const d = await apiFetch('/admin-dashboard/coin-freeze');
    const frozen = !!(d.data && d.data.globallyFrozen);

    if (statusEl) {
      statusEl.textContent = frozen ? 'مجمدة — لا أحد يستطيع استخدام الكوينزات' : 'غير مجمدة — الكوينزات تعمل طبيعياً';
      statusEl.className = frozen ? 'badge badge-rejected' : 'badge badge-approved';
    }
    const bFreeze = document.getElementById('btnFreezeCoins');
    const bUnfreeze = document.getElementById('btnUnfreezeCoins');
    if (bFreeze) bFreeze.disabled = frozen;
    if (bUnfreeze) bUnfreeze.disabled = !frozen;

    const tb = document.querySelector('#coinFreezeTable tbody');
    if (tb) {
      tb.innerHTML = '';
      ((d.data && d.data.frozenUsers) || []).forEach((u) => {
        const tr = document.createElement('tr');
        tr.innerHTML = `
          <td>${u.id}</td>
          <td>${escapeHtml(u.name || '')}</td>
          <td>${escapeHtml(String(u.displayId ?? '—'))}</td>
          <td>${escapeHtml(String(u.coinsBalance ?? '0'))}</td>
          <td><div class="td-actions">
            <button class="btn-outline" onclick="unfreezeUserCoins(${u.id})">فك التجميد</button>
          </div></td>`;
        tb.appendChild(tr);
      });
    }
  } catch (e) {
    if (statusEl) {
      statusEl.textContent = 'تعذر التحميل';
      statusEl.className = 'badge badge-pending';
    }
    showToast('❌ ' + (e?.message || 'فشل تحميل حالة تجميد الكوينزات'));
  }
};

window.setCoinFreezeGlobal = async function (frozen) {
  const title = frozen ? 'تجميد كوينزات كل المستخدمين' : 'فك تجميد الكوينزات';
  const text = frozen
    ? 'لن يستطيع أي مستخدم استخدام الكوينزات (هدايا، ألعاب، متجر…) حتى تقوم بفك التجميد. الأرصدة لن تتغير. متابعة؟'
    : 'سيعود كل المستخدمين لاستخدام الكوينزات طبيعياً (ما عدا الحسابات المجمدة بالـ ID). متابعة؟';

  await new Promise((resolve) => openConfirmModal(title, text, async () => {
    await apiFetch('/admin-dashboard/coin-freeze', 'PATCH', { frozen });
    resolve();
  }));

  showToast(frozen ? '✓ تم تجميد الكوينزات لكل المستخدمين' : '✓ تم فك تجميد الكوينزات');
  await loadCoinFreeze();
};

window.setUserCoinFreeze = async function (frozen) {
  try {
    const input = document.getElementById('coinFreezeUserId');
    const id = Number(input && input.value);
    if (!Number.isFinite(id) || id <= 0) return showToast('❗ أدخل رقم مستخدم صحيح');

    // The typed number is the ID shown on the profile (displayId); the server
    // resolves it and names the account back, so a typo is visible.
    const r = await apiFetch(`/admin-dashboard/users/${id}/coin-freeze`, 'PATCH', { frozen });
    if (input) input.value = '';
    const who = r && r.data ? `${r.data.name || ''} #${r.data.displayId ?? r.data.userId}`.trim() : '';
    showToast((frozen ? '✓ تم تجميد كوينزات ' : '✓ تم فك تجميد كوينزات ') + who);
    await loadCoinFreeze();
  } catch (e) {
    showToast('❌ ' + (e?.message || 'فشل'));
  }
};

window.unfreezeUserCoins = async function (id) {
  try {
    // From the frozen list, which carries the real row id.
    await apiFetch(`/admin-dashboard/users/${id}/coin-freeze?by=id`, 'PATCH', { frozen: false });
    showToast('✓ تم فك تجميد الحساب');
    await loadCoinFreeze();
  } catch (e) {
    showToast('❌ ' + (e?.message || 'فشل'));
  }
};

// --- Edit profile (name + gender) ---
window.openEditProfileModal = function (userId, name, gender, nameLocked) {
  selectedUserId = userId;
  document.getElementById("editName").value = name || "";
  document.getElementById("editGender").value = String(gender || "").toLowerCase();
  document.getElementById("editNameLocked").checked = !!nameLocked;
  document.getElementById("editProfileModal").classList.remove("hidden");
};

window.closeEditProfileModal = function () {
  selectedUserId = null;
  document.getElementById("editProfileModal").classList.add("hidden");
};

window.confirmEditProfile = async function () {
  try {
    if (!selectedUserId) return showToast("❗ اختر مستخدماً أولاً");
    const name = document.getElementById("editName").value.trim();
    const gender = document.getElementById("editGender").value;
    const nameLocked = document.getElementById("editNameLocked").checked;
    const body = { nameLocked };
    if (name) body.name = name;
    if (gender) body.gender = gender;

    await apiFetch(`/admin-dashboard/users/${selectedUserId}/profile`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });

    showToast("✓ تم حفظ التعديلات");
    closeEditProfileModal();
    await loadUsers();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to update profile"));
  }
};

// --- Manual override: level / xp / vipLevel (#12, #18) ---
let progressionOriginal = { level: "", xp: "", vipLevel: "" };
window.openProgressionModal = function (userId, level, xp, vipLevel) {
  selectedUserId = userId;
  progressionOriginal = {
    level: level == null ? "" : String(level),
    xp: xp == null ? "" : String(xp),
    vipLevel: vipLevel == null ? "" : String(vipLevel),
  };
  document.getElementById("progLevel").value = level ?? "";
  document.getElementById("progXp").value = xp ?? "";
  document.getElementById("progVip").value = vipLevel ?? "";
  document.getElementById("progressionModal").classList.remove("hidden");
};

window.closeProgressionModal = function () {
  selectedUserId = null;
  document.getElementById("progressionModal").classList.add("hidden");
};

window.confirmEditProgression = async function () {
  try {
    if (!selectedUserId) return showToast("❗ اختر مستخدماً أولاً");
    const body = {};
    const level = document.getElementById("progLevel").value;
    const xp = document.getElementById("progXp").value;
    const vip = document.getElementById("progVip").value;
    // Send only what the admin actually changed: the fields are prefilled, and
    // sending all three would reset counters of fields left untouched.
    if (level !== "" && level !== progressionOriginal.level) body.level = Number(level);
    if (xp !== "" && xp !== progressionOriginal.xp) body.xp = Number(xp);
    if (vip !== "" && vip !== progressionOriginal.vipLevel) body.vipLevel = Number(vip);
    if (Object.keys(body).length === 0) return showToast("❗ عدّل حقلاً واحداً على الأقل");

    await apiFetch(`/admin-dashboard/users/${selectedUserId}/progression`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });

    showToast("✓ تم حفظ المستوى/VIP");
    closeProgressionModal();
    await loadUsers();
  } catch (e) {
    showToast("❌ خطأ: " + (e?.message || "Failed to update progression"));
  }
};

// ============================================================
// EVENT LISTENERS
// ============================================================
document.getElementById("btnSave").addEventListener("click", () => {
  const normalized = normalizeApiBase(apiEl.value);
  apiEl.value = normalized;
  localStorage.setItem(LS_API, normalized);
  apiBaseText.textContent = normalized || "--";
  // sync settings input
  const settingsInput = document.getElementById("apiBaseSettings");
  if (settingsInput) settingsInput.value = normalized;
  showToast("✓ تم حفظ قاعدة الـ API");
});

document.getElementById("btnSaveSettings")?.addEventListener("click", () => {
  const normalized = normalizeApiBase(document.getElementById("apiBaseSettings").value);
  apiEl.value = normalized;
  localStorage.setItem(LS_API, normalized);
  apiBaseText.textContent = normalized || "--";
  const settingsInput = document.getElementById("apiBaseSettings");
  if (settingsInput) settingsInput.value = normalized;
  showToast("✓ تم حفظ الإعدادات");
});

document.getElementById("btnReload").addEventListener("click", async () => {
  try {
    await loadAll();
    showToast("✓ تم تحديث البيانات");
  } catch (e) {
    showToast("خطأ: " + e.message);
  }
});

async function handleLogin() {
  try {
    const email    = document.getElementById("loginEmail").value.trim();
    const password = document.getElementById("loginPassword").value;
    if (!email || !password) return showToast("أدخل الإيميل وكلمة المرور");

    await doLogin(email, password);
    setAuthState(true, "متصل ✓");
    showToast("✓ تم تسجيل الدخول");
    await loadAll();
  } catch (e) {
    showToast("فشل تسجيل الدخول: " + e.message);
  }
}

document.getElementById("loginForm")?.addEventListener("submit", async (e) => {
  e.preventDefault();
  await handleLogin();
});

document.getElementById("btnLogin").addEventListener("click", async (e) => {
  e.preventDefault();
  await handleLogin();
});

document.getElementById("btnLogout").addEventListener("click", async () => {
  try {
    await doLogout();
    setAuthState(false, "غير مسجل");
    showToast("✓ تم تسجيل الخروج");
  } catch (e) {
    showToast("خطأ: " + e.message);
  }
});

document.getElementById("btnUsers").addEventListener("click", async () => {
  try { await loadUsers();    showToast("✓ تم تحميل المستخدمين"); } catch (e) { showToast("خطأ: " + e.message); }
});

document.getElementById("btnRooms").addEventListener("click", async () => {
  try { await loadRooms();    showToast("✓ تم تحميل الغرف"); }        catch (e) { showToast("خطأ: " + e.message); }
});
document.getElementById("btnRoomSearch")?.addEventListener("click", async () => {
  try { await loadRooms(); } catch (e) { showToast("خطأ: " + e.message); }
});
document.getElementById("roomSearch")?.addEventListener("keydown", async (ev) => {
  if (ev.key === "Enter") { try { await loadRooms(); } catch (e) { showToast("خطأ: " + e.message); } }
});

document.getElementById("btnAgencies").addEventListener("click", async () => {
  try { await loadAgencies(); showToast("✓ تم تحميل الوكالات"); }     catch (e) { showToast("خطأ: " + e.message); }
});
document.getElementById("agencySearch")?.addEventListener("keydown", async (ev) => {
  if (ev.key === "Enter") { try { await loadAgencies(); } catch (e) { showToast("خطأ: " + e.message); } }
});
document.getElementById("agencyType")?.addEventListener("change", async () => {
  try { await loadAgencies(); } catch (e) { showToast("خطأ: " + e.message); }
});

document.getElementById("btnTransactions")?.addEventListener("click", () => loadTransactions().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnTopups")?.addEventListener("click", () => loadTopups().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnReports")?.addEventListener("click", () => loadReports().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnAnalytics")?.addEventListener("click", () => loadAnalytics().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnLeaderboard")?.addEventListener("click", () => loadLeaderboard().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnTopSupporters")?.addEventListener("click", () => loadTopSupporters().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnBroadcast")?.addEventListener("click", () => sendBroadcast().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnQuests")?.addEventListener("click", () => loadQuests().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnQuestCreate")?.addEventListener("click", () => createQuest().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnAdvancedRefresh")?.addEventListener("click", () => loadAdvanced().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnLoadGifts")?.addEventListener("click", () => loadGifts().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("giftSaveBtn")?.addEventListener("click", () => saveGift().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("giftUploadImageBtn")?.addEventListener("click", () => uploadGiftImage().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("giftUploadVideoBtn")?.addEventListener("click", () => uploadGiftVideo().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnAddGift")?.addEventListener("click", () => openGiftModal().catch(e => showToast("خطأ: " + e.message)));

// ============================================================
// ADMINS (#22, #23) — roster + role management (super-admin only mutates)
// ============================================================
let currentAdminIsSuper = null; // null = not yet known, else boolean

// Resolves currentAdminIsSuper once and caches it; safe to call from any
// section (ban modal, admins tab, ...) without depending on load order.
async function ensureAdminRoleKnown() {
  if (currentAdminIsSuper !== null) return currentAdminIsSuper;
  try {
    const me = await apiFetch("/admin-dashboard/me");
    currentAdminIsSuper = !!(me.data && me.data.isSuperAdmin);
  } catch { currentAdminIsSuper = false; }
  return currentAdminIsSuper;
}

async function loadAdmins() {
  // Learn the current dashboard user's own role to gate the controls.
  await ensureAdminRoleKnown();

  const note = document.getElementById("adminsSuperNote");
  if (note) note.style.display = currentAdminIsSuper ? "none" : "block";

  // F2 — a normal admin cannot assign anyone, so do not show him the control.
  // It used to stay visible and simply return a raw 403 when pressed, which is
  // exactly the "no ability to assign" the client reported.
  const grantBox = document.getElementById("adminGrantId");
  const grantBtn = document.getElementById("btnGrantAdmin");
  if (grantBox) grantBox.style.display = currentAdminIsSuper ? "" : "none";
  if (grantBtn) grantBtn.style.display = currentAdminIsSuper ? "" : "none";

  const d = await apiFetch("/admin-dashboard/admins");
  const rows = d.data || [];
  const tbody = document.querySelector("#adminsTable tbody");
  tbody.innerHTML = "";
  for (const a of rows) {
    const role = a.isSuperAdmin
      ? '<span class="badge badge-admin">سوبر أدمن</span>'
      : '<span class="badge">أدمن</span>';
    const did = Number(a.displayId || 0) >= 10000 ? `#${a.displayId}` : "—";
    let actions = "—";
    if (currentAdminIsSuper) {
      const superBtn = a.isSuperAdmin
        ? `<button class="btn-outline" onclick="setSuperAdmin(${a.id}, false)">إلغاء سوبر</button>`
        : `<button class="btn-ok" onclick="setSuperAdmin(${a.id}, true)">ترقية لسوبر</button>`;
      actions = `<div class="td-actions">${superBtn}
        <button class="btn-bad" onclick="revokeAdmin(${a.id})">إلغاء الأدمن</button></div>`;
    }
    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><span class="cell-id">${escapeHtml(a.id ?? "")}</span></td>
      <td><span class="cell-id">${escapeHtml(did)}</span></td>
      <td>${escapeHtml(a.name ?? "")}</td>
      <td>${role}</td>
      <td>${actions}</td>`;
    tbody.appendChild(tr);
  }
  document.getElementById("adminsMeta").textContent = `إجمالي المشرفين: ${rows.length}`;
}

async function grantAdmin() {
  const id = (document.getElementById("adminGrantId")?.value || "").trim();
  if (!id) return showToast("أدخل رقم المستخدم");
  await apiFetch(`/admin-dashboard/admins/${encodeURIComponent(id)}/grant`, "POST");
  document.getElementById("adminGrantId").value = "";
  showToast("✓ تم تعيين الأدمن");
  await loadAdmins();
}

async function revokeAdmin(userId) {
  if (!confirm("إلغاء صلاحية الأدمن عن هذا المستخدم؟")) return;
  try {
    await apiFetch(`/admin-dashboard/admins/${userId}/revoke`, "POST");
    showToast("✓ تم إلغاء الأدمن");
    await loadAdmins();
  } catch (e) { showToast("خطأ: " + e.message); }
}

async function setSuperAdmin(userId, value) {
  try {
    await apiFetch(`/admin-dashboard/admins/${userId}/super`, "PATCH", { value });
    showToast(value ? "✓ تمت الترقية لسوبر أدمن" : "✓ تم إلغاء السوبر أدمن");
    await loadAdmins();
  } catch (e) { showToast("خطأ: " + e.message); }
}
window.revokeAdmin = revokeAdmin;
window.setSuperAdmin = setSuperAdmin;

document.getElementById("btnAdmins")?.addEventListener("click", () => loadAdmins().catch(e => showToast("خطأ: " + e.message)));
document.getElementById("btnGrantAdmin")?.addEventListener("click", () => grantAdmin().catch(e => showToast("خطأ: " + e.message)));


document.getElementById("btnUsersExport")?.addEventListener("click", () => downloadCSV("users.csv", lastUsersRows));
document.getElementById("btnTransactionsExport")?.addEventListener("click", () => downloadCSV("transactions.csv", lastTransactionsRows));
document.getElementById("btnTopupsExport")?.addEventListener("click", () => downloadCSV("topups.csv", lastTopupsRows));
document.getElementById("btnReportsExport")?.addEventListener("click", () => downloadCSV("reports.csv", lastReportsRows));
document.getElementById("btnLeaderboardExport")?.addEventListener("click", () => downloadCSV("leaderboard.csv", lastLeaderboardRows));
document.getElementById("btnLiveToggle")?.addEventListener("click", (e) => {
  liveMode = !liveMode;
  e.target.textContent = liveMode ? "إيقاف التحديث الحي" : "تشغيل التحديث الحي";
  if (liveMode) startLiveRefresh(); else stopLiveRefresh();
});

function startLiveRefresh() {
  stopLiveRefresh();
  liveTimer = setInterval(() => {
    if (!liveMode || document.hidden) return;
    if (isSectionActive("section-overview")) loadOverview().catch(()=>{});
    if (isSectionActive("section-advanced")) loadAdvanced().catch(()=>{});
  }, 30000);
}
function stopLiveRefresh() { if (liveTimer) clearInterval(liveTimer); liveTimer = null; }

// expose for inline agency buttons
window.setAgencyStatus = setAgencyStatus;

// ============================================================
// VIP LEVELS
// ============================================================
const VIP_BASE_STEP = 500000;

// Group 10 state: all store items (app + private) and per-level reward selections.
let vipAllProducts = [];
const vipRewardSelections = {}; // level -> Set of item ids
let vipRewardsEditingLevel = null;

const VIP_REWARD_TYPE_LABELS = {
  BADGE: "شارة",
  FRAME: "إطار",
  PROFILE_FRAME: "إطار",
  ENTRANCE_BANNER: "مدخل",
  ENTRANCE_EFFECT: "مركبة",
  CHAT_BUBBLE: "فقاعة دردشة",
};

window.loadVipLevels = async function () {
  const tbody = document.querySelector("#vipTable tbody");
  if (!tbody) return;

  const [levelsRes, productsRes] = await Promise.all([
    apiFetchAny(["/admin-dashboard/vip-levels", "/admin/vip-levels"]),
    apiFetchAny(["/admin-products/products", "/store/products"]),
  ]);
  const saved = {};
  for (const c of levelsRes.data || []) saved[c.level] = c;
  vipAllProducts = productsRes.data || productsRes.products || [];
  const frames = vipAllProducts.filter(p => /frame/i.test(String(p.type || "")));

  // Render saved tiers only.
  const levels = [...new Set([
    ...Object.keys(saved).map(Number),
  ])].sort((a, b) => a - b);

  tbody.innerHTML = "";
  for (const level of levels) {
    const c = saved[level] || {};
    vipRewardSelections[level] = new Set(c.rewardItemIds || []);
    const badge = normalizeGiftImageUrl(c.badgeUrl);
    const options = ['<option value="">— بدون إطار —</option>']
      .concat(frames.map(p =>
        `<option value="${p.id}" ${String(c.frameItemId) === String(p.id) ? "selected" : ""}>${escapeHtml(p.name)}</option>`))
      .join("");

    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><strong>VIP ${level}</strong></td>
      <td><input id="vip_name_${level}" class="form-input" style="max-width:140px" value="${escapeHtml(c.name || "VIP " + level)}" /></td>
      <td><input id="vip_threshold_${level}" type="number" class="form-input" style="max-width:160px" value="${c.threshold ?? level * VIP_BASE_STEP}" /></td>
      <td><input id="vip_price_${level}" type="number" min="0" class="form-input" style="max-width:140px"
                 placeholder="لا يُباع" value="${c.priceCoins ?? ""}" title="سعر شراء المستوى بالكوينز — فارغ = غير معروض للبيع" /></td>
      <td><input id="vip_duration_${level}" type="number" min="0" class="form-input" style="max-width:110px"
                 placeholder="أبدي" value="${c.durationDays ?? ""}" title="مدة المستوى المُشترى بالأيام — فارغ = أبدي" /></td>
      <td>
        <div style="display:flex;align-items:center;gap:8px;">
          <img id="vip_badge_preview_${level}" src="${badge}" width="40" height="40"
               style="border-radius:8px;object-fit:contain;${badge ? "" : "display:none;"}" />
          <input id="vip_badge_url_${level}" type="hidden" value="${escapeHtml(c.badgeUrl || "")}" />
          <input id="vip_badge_file_${level}" type="file" accept="image/*" style="display:none"
                 onchange="uploadVipBadge(${level})" />
          <button class="btn btn-outline" onclick="document.getElementById('vip_badge_file_${level}').click()">رفع الشارة</button>
        </div>
      </td>
      <td><select id="vip_frame_${level}" class="form-select" style="max-width:180px">${options}</select></td>
      <td style="text-align:center">
        <input id="vip_anim_avatar_${level}" type="checkbox" ${c.allowAnimatedAvatar ? "checked" : ""}
               title="الصورة الشخصية المتحركة (GIF). أقل مستوى مُفعّل يمنح الخاصية له ولكل ما فوقه." />
      </td>
      <td>
        <div style="display:flex;align-items:center;gap:6px;">
          <input id="vip_color_pick_${level}" type="color" value="${(/^#[0-9a-fA-F]{6}/.exec(c.nameColor || VIP_DEFAULT_NAME_COLORS[level] || '#FFFFFF') || ['#FFFFFF'])[0]}"
                 oninput="document.getElementById('vip_color_${level}').value=this.value.toUpperCase();vipColorPreview(${level})" style="width:36px;height:30px;padding:0;border:none;background:none" />
          <input id="vip_color_${level}" class="form-input" style="max-width:110px;direction:ltr" placeholder="#FFD700"
                 value="${escapeHtml(c.nameColor || "")}" oninput="vipColorPreview(${level})" title="لون اسم المستخدم لهذا المستوى (HEX). فارغ = اللون الافتراضي" />
          <span id="vip_color_preview_${level}" style="font-weight:800;padding:2px 8px;border-radius:6px;background:#1b1530;color:${escapeHtml(c.nameColor || VIP_DEFAULT_NAME_COLORS[level] || '#FFFFFF')}">اسم المستخدم</span>
        </div>
      </td>
      <td><button class="btn btn-outline" id="vip_rewards_btn_${level}" onclick="openVipRewardsModal(${level})">🎁 منتجات (${vipRewardSelections[level].size})</button></td>
      <td><button class="btn btn-primary" onclick="saveVipLevel(${level})">حفظ</button> <button class="btn btn-outline" onclick="deleteVipLevel(${level})" title="حذف المستوى">حذف</button></td>
    `;
    tbody.appendChild(tr);
  }
};

// SPEC52 #7 — default name colours (server applies the same defaults).
const VIP_DEFAULT_NAME_COLORS = { 1: "#FFFFFF", 2: "#4CAF50", 3: "#2196F3", 4: "#9C27B0", 5: "#FFD700" };
window.vipColorPreview = function (level) {
  const v = (document.getElementById(`vip_color_${level}`)?.value || "").trim();
  const el = document.getElementById(`vip_color_preview_${level}`);
  if (!el) return;
  el.style.color = /^#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/.test(v) ? v : (VIP_DEFAULT_NAME_COLORS[level] || "#FFFFFF");
  const pick = document.getElementById(`vip_color_pick_${level}`);
  if (pick && /^#[0-9a-fA-F]{6}$/.test(v)) pick.value = v;
};

// Add a brand-new tier: save level + required coins, then edit it in the table.
window.addVipTier = async function () {
  try {
    const level = Number(document.getElementById("newVipLevel").value);
    const threshold = Number(document.getElementById("newVipThreshold").value);
    if (!level || level < 1 || level > 100) return showToast("❗ رقم المستوى يجب أن يكون 1-100");
    if (!threshold || threshold < 1) return showToast("❗ أدخل عدد الكوينز المطلوبة");
    const priceCoins = Number(document.getElementById("newVipPrice")?.value || 0);
    const durationDays = Number(document.getElementById("newVipDuration")?.value || 0);
    await apiFetchAny(["/admin-dashboard/vip-levels", "/admin/vip-levels"], {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ level, name: `VIP ${level}`, threshold, priceCoins, durationDays }),
    });
    document.getElementById("newVipLevel").value = "";
    document.getElementById("newVipThreshold").value = "";
    if (document.getElementById("newVipPrice")) document.getElementById("newVipPrice").value = "";
    if (document.getElementById("newVipDuration")) document.getElementById("newVipDuration").value = "";
    showToast(`✓ تم إضافة مستوى VIP ${level}`);
    await loadVipLevels();
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

// Rewards picker: checkboxes over all store items (app + private), grouped by type.
window.openVipRewardsModal = function (level) {
  vipRewardsEditingLevel = level;
  const selected = vipRewardSelections[level] || new Set();
  document.getElementById("vipRewardsSub").textContent =
    `VIP ${level} — اختر الشارات/الإطارات/المداخل التي تُمنح تلقائياً (من متجر التطبيق أو الخاص)`;

  const groups = {};
  for (const p of vipAllProducts) {
    const label = VIP_REWARD_TYPE_LABELS[p.type] || p.type;
    (groups[label] = groups[label] || []).push(p);
  }

  const listEl = document.getElementById("vipRewardsList");
  listEl.innerHTML = Object.entries(groups).map(([label, items]) => `
    <div style="margin-bottom:10px">
      <div class="form-card-title" style="margin-bottom:4px">${escapeHtml(label)}</div>
      ${items.map(p => `
        <label style="display:flex;align-items:center;gap:8px;padding:4px 2px;cursor:pointer">
          <input type="checkbox" class="vip-reward-check" value="${p.id}" ${selected.has(p.id) ? "checked" : ""} />
          <span>${escapeHtml(p.name)}</span>
          <span class="cell-muted">${p.price_coins ?? 0} coins${p.is_private ? " · 🔒 خاص" : ""}</span>
        </label>`).join("")}
    </div>`).join("") || '<p class="cell-muted">لا توجد منتجات في المتجر — أضف منتجات أولاً</p>';

  document.getElementById("vipRewardsModal").classList.remove("hidden");
};

window.closeVipRewardsModal = function () {
  vipRewardsEditingLevel = null;
  document.getElementById("vipRewardsModal").classList.add("hidden");
};

window.confirmVipRewards = function () {
  const level = vipRewardsEditingLevel;
  if (level == null) return;
  const checked = [...document.querySelectorAll(".vip-reward-check:checked")].map(el => el.value);
  vipRewardSelections[level] = new Set(checked);
  const btn = document.getElementById(`vip_rewards_btn_${level}`);
  if (btn) btn.textContent = `🎁 منتجات (${checked.length})`;
  closeVipRewardsModal();
  showToast(`اختيار VIP ${level} جاهز — اضغط حفظ لتثبيته`);
};

window.uploadVipBadge = async function (level) {
  try {
    const file = document.getElementById(`vip_badge_file_${level}`)?.files?.[0];
    if (!file) return;
    const formData = new FormData();
    formData.append("image", file);
    const d = await apiFetch("/upload/image", { method: "POST", body: formData });
    const url = d?.url || d?.imageUrl;
    if (!url) throw new Error("لم يتم إرجاع رابط الصورة");
    document.getElementById(`vip_badge_url_${level}`).value = url;
    const preview = document.getElementById(`vip_badge_preview_${level}`);
    preview.src = normalizeGiftImageUrl(url);
    preview.style.display = "block";
    showToast(`✓ تم رفع شارة VIP ${level} — اضغط حفظ`);
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

window.saveVipLevel = async function (level) {
  try {
    const body = {
      level,
      name: document.getElementById(`vip_name_${level}`).value.trim() || `VIP ${level}`,
      threshold: Number(document.getElementById(`vip_threshold_${level}`).value || 0),
      badgeUrl: document.getElementById(`vip_badge_url_${level}`).value || undefined,
      frameItemId: document.getElementById(`vip_frame_${level}`).value || undefined,
      // Empty price = off sale, empty duration = the bought tier never expires.
      // Sent as 0 so the server stores null rather than leaving the old value.
      priceCoins: Number(document.getElementById(`vip_price_${level}`)?.value || 0),
      durationDays: Number(document.getElementById(`vip_duration_${level}`)?.value || 0),
      // Group 10: the multi-item grant list picked in the rewards modal.
      rewardItemIds: [...(vipRewardSelections[level] || new Set())],
      // A16: animated (GIF) profile photo. The server treats the LOWEST ticked
      // tier as the floor, so ticking VIP10 alone grants VIP10 and everything
      // above it - "VIP10 وما فوق".
      allowAnimatedAvatar: !!document.getElementById(`vip_anim_avatar_${level}`)?.checked,
      // SPEC52 #7 — '' = back to the default colour of this tier.
      nameColor: (document.getElementById(`vip_color_${level}`)?.value || "").trim(),
    };
    if (body.nameColor && !/^#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/.test(body.nameColor)) return showToast("❗ اللون يجب أن يكون HEX مثل #FFD700");
    await apiFetchAny(["/admin-dashboard/vip-levels", "/admin/vip-levels"], {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    showToast(`✓ تم حفظ VIP ${level}`);
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

// ============================================================
// LV LEVELS (مستويات LV) — the XP counterpart of the VIP tiers.
// A level with no saved threshold shows the built-in curve value
// ((level-1)^2 * 100) as a hint; nothing is applied until you press حفظ, so
// opening this page never changes anyone's level.
// ============================================================
const lvRewardSelections = {}; // level -> Set of item ids
let lvAllProducts = [];
let lvRewardsEditingLevel = null;

const lvFormulaThreshold = (level) => Math.pow(level - 1, 2) * 100;

window.loadLvLevels = async function () {
  const tbody = document.querySelector("#lvTable tbody");
  if (!tbody) return;

  const [levelsRes, productsRes] = await Promise.all([
    apiFetchAny(["/admin-dashboard/levels", "/admin/levels"]),
    apiFetchAny(["/admin-products/products", "/store/products"]),
  ]);
  const saved = {};
  for (const c of levelsRes.data || []) saved[c.level] = c;
  lvAllProducts = productsRes.data || productsRes.products || [];

  const levels = [...new Set([
    ...Object.keys(saved).map(Number),
  ])].sort((a, b) => a - b);

  tbody.innerHTML = "";
  for (const level of levels) {
    const c = saved[level] || {};
    const isConfigured = c.threshold != null;
    lvRewardSelections[level] = new Set(c.rewardItemIds || []);
    const badge = normalizeGiftImageUrl(c.badgeUrl);

    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><strong>LV ${level}</strong>${isConfigured ? "" : ' <span class="settings-hint">(افتراضي)</span>'}</td>
      <td><input id="lv_name_${level}" class="form-input" style="max-width:140px" value="${escapeHtml(c.name || "LV " + level)}" /></td>
      <td><input id="lv_threshold_${level}" type="number" min="0" class="form-input" style="max-width:160px" value="${c.threshold ?? lvFormulaThreshold(level)}" /></td>
      <td>
        <div style="display:flex;align-items:center;gap:8px;">
          <img id="lv_badge_preview_${level}" src="${badge}" width="40" height="40"
               style="border-radius:8px;object-fit:contain;${badge ? "" : "display:none;"}" />
          <input id="lv_badge_url_${level}" type="hidden" value="${escapeHtml(c.badgeUrl || "")}" />
          <input id="lv_badge_file_${level}" type="file" accept="image/*" style="display:none"
                 onchange="uploadLvBadge(${level})" />
          <button class="btn btn-outline" onclick="document.getElementById('lv_badge_file_${level}').click()">رفع الشارة</button>
        </div>
      </td>
      <td><button class="btn btn-outline" id="lv_rewards_btn_${level}" onclick="openLvRewardsModal(${level})">🎁 منتجات (${lvRewardSelections[level].size})</button></td>
      <td>
        <button class="btn btn-primary" onclick="saveLvLevel(${level})">حفظ</button>
        ${isConfigured ? `<button class="btn btn-outline" onclick="backfillLvRewards(${level})" title="منح منتجات هذا المستوى لمن بلغه بالفعل">🎁 بأثر رجعي</button>` : ""}
        <button class="btn btn-outline" onclick="deleteLvLevel(${level})" title="حذف المستوى">حذف</button>
      </td>
    `;
    tbody.appendChild(tr);
  }
};

window.addLvTier = async function () {
  try {
    const level = Number(document.getElementById("newLvLevel").value);
    const thresholdRaw = document.getElementById("newLvThreshold").value;
    const threshold = Number(thresholdRaw);
    if (!level || level < 1 || level > 100) return showToast("❗ رقم المستوى يجب أن يكون 1-100");
    if (thresholdRaw === "" || !Number.isFinite(threshold) || threshold < 0) {
      return showToast("❗ أدخل عدد الكوينزات المُهداة المطلوبة");
    }
    await apiFetchAny(["/admin-dashboard/levels", "/admin/levels"], {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ level, name: `LV ${level}`, threshold }),
    });
    document.getElementById("newLvLevel").value = "";
    document.getElementById("newLvThreshold").value = "";
    showToast(`✓ تم إضافة مستوى LV ${level}`);
    await loadLvLevels();
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

window.openLvRewardsModal = function (level) {
  lvRewardsEditingLevel = level;
  const selected = lvRewardSelections[level] || new Set();
  document.getElementById("lvRewardsSub").textContent =
    `LV ${level} — اختر المنتجات التي تُمنح تلقائياً عند بلوغ هذا المستوى`;

  const groups = {};
  for (const p of lvAllProducts) {
    const label = VIP_REWARD_TYPE_LABELS[p.type] || p.type;
    (groups[label] = groups[label] || []).push(p);
  }

  const listEl = document.getElementById("lvRewardsList");
  listEl.innerHTML = Object.entries(groups).map(([label, items]) => `
    <div style="margin-bottom:10px">
      <div class="form-card-title" style="margin-bottom:4px">${escapeHtml(label)}</div>
      ${items.map(p => `
        <label style="display:flex;align-items:center;gap:8px;padding:4px 2px;cursor:pointer">
          <input type="checkbox" class="lv-reward-check" value="${p.id}" ${selected.has(p.id) ? "checked" : ""} />
          <span>${escapeHtml(p.name)}</span>
          <span class="cell-muted">${p.price_coins ?? 0} coins${p.is_private ? " · 🔒 خاص" : ""}</span>
        </label>`).join("")}
    </div>`).join("") || '<p class="cell-muted">لا توجد منتجات في المتجر — أضف منتجات أولاً</p>';

  document.getElementById("lvRewardsModal").classList.remove("hidden");
};

window.closeLvRewardsModal = function () {
  lvRewardsEditingLevel = null;
  document.getElementById("lvRewardsModal").classList.add("hidden");
};

window.confirmLvRewards = function () {
  const level = lvRewardsEditingLevel;
  if (level == null) return;
  const checked = [...document.querySelectorAll(".lv-reward-check:checked")].map(el => el.value);
  lvRewardSelections[level] = new Set(checked);
  const btn = document.getElementById(`lv_rewards_btn_${level}`);
  if (btn) btn.textContent = `🎁 منتجات (${checked.length})`;
  closeLvRewardsModal();
  showToast(`اختيار LV ${level} جاهز — اضغط حفظ لتثبيته`);
};

window.uploadLvBadge = async function (level) {
  try {
    const file = document.getElementById(`lv_badge_file_${level}`)?.files?.[0];
    if (!file) return;
    const formData = new FormData();
    formData.append("image", file);
    const d = await apiFetch("/upload/image", { method: "POST", body: formData });
    const url = d?.url || d?.imageUrl;
    if (!url) throw new Error("لم يتم إرجاع رابط الصورة");
    document.getElementById(`lv_badge_url_${level}`).value = url;
    const preview = document.getElementById(`lv_badge_preview_${level}`);
    preview.src = normalizeGiftImageUrl(url);
    preview.style.display = "block";
    showToast(`✓ تم رفع شارة LV ${level} — اضغط حفظ`);
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

window.saveLvLevel = async function (level) {
  try {
    const body = {
      level,
      name: document.getElementById(`lv_name_${level}`).value.trim() || `LV ${level}`,
      threshold: Number(document.getElementById(`lv_threshold_${level}`).value || 0),
      badgeUrl: document.getElementById(`lv_badge_url_${level}`).value || undefined,
      rewardItemIds: [...(lvRewardSelections[level] || new Set())],
    };
    await apiFetchAny(["/admin-dashboard/levels", "/admin/levels"], {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    showToast(`✓ تم حفظ LV ${level}`);
    await loadLvLevels();
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

// Retroactive grant: hands the configured items to users who are already at or
// above a tier. Safe to press repeatedly — the server skips existing grants and
// reports only what it actually created.
window.backfillLvRewards = async function (level) {
  const scope = level ? `المستوى LV ${level}` : "كل المستويات";
  if (!confirm(`منح منتجات ${scope} لكل المستخدمين الذين بلغوه بالفعل؟`)) return;
  try {
    const d = await apiFetchAny(["/admin-dashboard/levels/backfill", "/admin/levels/backfill"], {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(level ? { level } : {}),
    });
    const granted = d?.data?.grantedRows ?? 0;
    const users = d?.data?.usersAffected ?? 0;
    const details = d?.data?.details || [];
    showToast(granted > 0
      ? `✓ تم منح ${granted} منتج لـ ${users} مستخدم`
      : "لا يوجد جديد — الجميع لديه هذه المنتجات بالفعل");
    showLvBackfillDetails(details, granted, users, scope);
  } catch (e) {
    showToast("❌ خطأ: " + e.message);
  }
};

// Per-tier breakdown of what the backfill did. "مُنح فعلياً" is 0 when everyone
// eligible already owned the items — that is a success, not a failure.
window.showLvBackfillDetails = function (details, granted, users, scope) {
  const tbody = document.querySelector("#lvBackfillTable tbody");
  if (!tbody) return;

  document.getElementById("lvBackfillSub").textContent =
    `${scope} — ${granted} منتج مُنح لـ ${users} مستخدم`;

  tbody.innerHTML = details.length
    ? details.map(r => `
        <tr>
          <td><strong>LV ${Number(r.level)}</strong></td>
          <td>${Number(r.users || 0)}</td>
          <td>${Number(r.items || 0)}</td>
          <td>${Number(r.granted || 0) > 0
            ? `<strong>${Number(r.granted)}</strong>`
            : '<span class="cell-muted">0 — موجود مسبقاً</span>'}</td>
        </tr>`).join("")
    : '<tr><td colspan="4" class="cell-muted">لا توجد مستويات بمنتجات مُهيأة — أضف منتجات لمستوى ثم أعد المحاولة</td></tr>';

  document.getElementById("lvBackfillModal").classList.remove("hidden");
};

window.closeLvBackfillModal = function () {
  document.getElementById("lvBackfillModal").classList.add("hidden");
};

// Delete saved tiers, with an explicit confirmation for occupied tiers.
async function deleteTier(level, vip) {
  if (!confirm(`حذف المستوى ${level}؟`)) return;
  const path = `/admin-dashboard/${vip ? 'vip-levels' : 'levels'}/${level}`;
  try {
    try { await apiFetch(path, { method: 'DELETE' }); }
    catch (e) {
      if (e.status !== 409 || !/^المستوى مستخدم/.test(String(e.message || '')) || !confirm(`${e.message} — نقل المستخدمين للمستوى الأقل وحذفه؟`)) throw e;
      await apiFetch(`${path}?force=1`, { method: 'DELETE' });
    }
    showToast('تم حذف المستوى');
    await (vip ? loadVipLevels() : loadLvLevels());
  } catch (e) { showToast(e.message); }
}
window.deleteVipLevel = level => deleteTier(level, true);
window.deleteLvLevel = level => deleteTier(level, false);

// ============================================================
// LOAD ALL
// ============================================================
// A manager / super-admin opening the panel on a phone used to fire ~20 heavy
// requests at once (analytics, leaderboard, transactions, gifts...) and then
// repeat them every 20s, which hung the phone. Boot now loads only what is on
// screen; the heavy sections load the first time they are opened.
function isSectionActive(id) { return document.getElementById(id)?.classList.contains("active"); }
let _advancedLoaded = false, _giftsLoaded = false;
document.querySelectorAll(".nav-item").forEach((item) => {
  item.addEventListener("click", () => {
    const sec = item.getAttribute("data-section");
    if (sec === "advanced" && !_advancedLoaded) { _advancedLoaded = true; loadAdvanced().catch(() => {}); }
    if (sec === "store" && !_giftsLoaded && document.getElementById("giftsTable")) { _giftsLoaded = true; loadGifts().catch(() => {}); }
  });
});
async function loadAll() {
  await loadOverview();
  await Promise.allSettled([loadUsers(), loadRooms(), loadAgencies()]);
}

// ============================================================
// BOOT
// ============================================================
(function init() {
  const raw = localStorage.getItem(LS_API) || "";
  const saved = normalizeApiBase(raw) || normalizeApiBase(apiEl.value) || getDefaultApiBase();
  if (saved && saved !== raw) localStorage.setItem(LS_API, saved);
  apiEl.value = saved;

  const settingsInput = document.getElementById("apiBaseSettings");
  if (settingsInput) settingsInput.value = saved;
  apiBaseText.textContent = saved || "--";

  checkAuth().then(ok => {
    if (ok) {
      loadAll().catch(e => showToast("خطأ: " + e.message));
      startLiveRefresh();
    }
  });

  // ===================== CP / TARGET SETTINGS =====================
  window.loadCpSettings = async function () {
    try {
      const res = await apiFetch("/settings");
      const s = (res && res.data) || {};
      const set = (id, v) => { const el = document.getElementById(id); if (el) el.value = v; };
      set("badgeSize", s.badge_size ?? "32");
      set("cpPerCoin", s.cp_per_coin ?? "1");
      set("cpTargetPerDollar", s.target_coins_per_dollar ?? "10000");
      set("cpLevelMultiplier", s.level_multiplier ?? "1.5");
      set("minSupportedBuild", s.min_supported_build ?? "0");
      set("updateTitle", s.update_title ?? "");
      set("updateMessage", s.update_message ?? "");
      set("updateStoreUrl", s.update_store_url ?? "");
    } catch (e) {
      showToast("تعذر تحميل إعدادات CP: " + e.message);
    }
  };

  window.saveCpSettings = async function () {
    try {
      const val = (id) => (document.getElementById(id) || {}).value;
      const body = {
        badge_size: val("badgeSize") || "32",
        cp_per_coin: val("cpPerCoin") || "1",
        target_coins_per_dollar: val("cpTargetPerDollar") || "10000",
        level_multiplier: val("cpLevelMultiplier") || "1.5",
        // Forced update. Sent as typed — "0" disables the gate.
        min_supported_build: String(Number(val("minSupportedBuild")) || 0),
        update_title: val("updateTitle") || "",
        update_message: val("updateMessage") || "",
        update_store_url: val("updateStoreUrl") || "",
      };
      await apiFetchAny(["/admin-dashboard/settings", "/admin/settings"], "PATCH", body);
      showToast("تم حفظ إعدادات CP ✓");
      await window.loadCpSettings();
    } catch (e) {
      showToast("فشل الحفظ: " + e.message);
    }
  };
})();


// ============================================================
// A15 / A14 — المكافآت
//
// Two independent ladders plus the room-support window. Every write reloads
// from the server rather than patching the table in place: the tables are small
// and a reload cannot drift out of sync with what was actually saved.
// ============================================================

const num = (v) => Number(v ?? 0).toLocaleString("en-US");

async function loadNameImageBans() {
  const [names, images, bypass] = await Promise.all(['name-bans', 'image-bans', 'ban-bypass'].map(p => apiFetch(`/admin-dashboard/${p}`)));
  const remove = (kind, id) => `<button class="btn btn-outline btn-sm" onclick="deleteNameImageBan('${kind}', ${id})">حذف</button>`;
  document.querySelector('#nameBansTable tbody').innerHTML = (names.data || []).map(r => `<tr><td>${escapeHtml(r.original)}</td><td>${remove('name-bans', r.id)}</td></tr>`).join('') || '<tr><td colspan="2">لا توجد أسماء محظورة</td></tr>';
  document.querySelector('#imageBansTable tbody').innerHTML = (images.data || []).map(r => {
    const url = /^(https?:\/\/|\/uploads\/)/i.test(r.sampleUrl || '') ? r.sampleUrl : '';
    return `<tr><td>${url ? `<img src="${escapeHtml(url)}" alt="صورة محظورة" width="64" height="64" loading="lazy" style="object-fit:cover" />` : 'بدون صورة'}</td><td>${remove('image-bans', r.id)}</td></tr>`;
  }).join('') || '<tr><td colspan="2">لا توجد صور محظورة</td></tr>';
  document.querySelector('#banBypassTable tbody').innerHTML = (bypass.data || []).map(r => `<tr><td>${r.user?.displayId ?? r.userId}</td><td>${escapeHtml(r.user?.name || '')}</td><td>${remove('ban-bypass', r.userId)}</td></tr>`).join('') || '<tr><td colspan="3">لا توجد استثناءات</td></tr>';
}
async function deleteNameImageBan(kind, id) {
  if (!confirm('تأكيد الحذف؟')) return;
  try { await apiFetch(`/admin-dashboard/${kind}/${id}`, 'DELETE'); await loadNameImageBans(); }
  catch (e) { showToast(e.message); }
}
async function addNameImageBypass() {
  try {
    await apiFetch('/admin-dashboard/ban-bypass', 'POST', { publicId: document.getElementById('banBypassId').value });
    document.getElementById('banBypassId').value = '';
    await loadNameImageBans();
  } catch (e) { showToast(e.message); }
}
async function banUserNameImage(userId, kind) {
  if (!confirm(kind === 'name' ? 'حظر الاسم الحالي ومنع استخدامه للجميع؟' : 'حظر الصورة الحالية ومنع استخدامها للجميع؟')) return;
  try {
    await apiFetch(`/admin-dashboard/${kind}-bans/user/${userId}`, 'POST', {});
    showToast('تم الحظر');
    await loadUsers();
  } catch (e) { showToast(e.message); }
}
async function loadPerRoomCups() {
  const result = await apiFetch('/admin-dashboard/rewards/room-cups');
  document.querySelector('#perRoomCupsTable tbody').innerHTML = (result.data || []).map(r => `<tr>
    <td>#${r.roomId} ${escapeHtml(r.roomName)}</td><td>${escapeHtml(r.ownerName)}</td>
    <td>${escapeHtml(r.support)} / ${escapeHtml(r.targetCoins)}${(r.levels || []).length > 1 ? `<br><small>${(r.levels || []).map(l => `${escapeHtml(l.targetCoins)}→${escapeHtml(l.rewardCoins)}`).join(' · ')}</small>` : ''}</td><td>${escapeHtml(r.ownerRewardCoins)}</td>
    <td>${escapeHtml(new Date(r.endsAt).toLocaleString('ar'))}</td><td>${escapeHtml(r.status)}</td>
    <td>${r.paidAt ? '—' : `<button class="btn btn-outline btn-sm" onclick="deletePerRoomCup(${r.id})">حذف</button>`}</td>
    </tr>`).join('') || '<tr><td colspan="7">لا توجد كؤوس</td></tr>';
}
async function savePerRoomCup() {
  const btn = document.getElementById('prc_save');
  if (btn.disabled) return;
  btn.disabled = true;
  try {
    await apiFetch('/admin-dashboard/rewards/room-cups', 'POST', {
      roomRef: document.getElementById('prc_room').value,
      targetCoins: document.getElementById('prc_target').value,
      ownerRewardCoins: document.getElementById('prc_reward').value,
      hours: document.getElementById('prc_hours').value,
      levels: (document.getElementById('prc_levels')?.value || '').split('\n')
        .map(l => l.split(/[,،\s]+/).filter(Boolean))
        .filter(p => p.length >= 2)
        .map(([targetCoins, rewardCoins]) => ({ targetCoins, rewardCoins })),
    });
    showToast('تمت إضافة الكأس');
    await loadPerRoomCups();
  } catch (e) { showToast(e.message); }
  finally { btn.disabled = false; }
}
async function loadRoomCupClaims() {
  const status = document.getElementById('rcc_status')?.value || 'all';
  const result = await apiFetch(`/admin-dashboard/rewards/room-cup-claims?status=${encodeURIComponent(status)}`);
  const fmt = d => d ? escapeHtml(new Date(d).toLocaleString('ar')) : '';
  document.querySelector('#roomCupClaimsTable tbody').innerHTML = (result.data || []).map(c => `<tr>
    <td>#${c.roomId} ${escapeHtml(c.roomName)}</td><td>${escapeHtml(c.userName)}${c.displayId ? ` (${escapeHtml(String(c.displayId))})` : ''}</td>
    <td>${escapeHtml(c.coins)}</td><td>${escapeHtml(c.source)}</td><td>✅ ${fmt(c.createdAt)}</td>
    <td>${c.claimedAt ? `✅ ${fmt(c.claimedAt)}` : '⏳ لسه'}</td></tr>`).join('') || '<tr><td colspan="6">لا توجد مكافآت</td></tr>';
}
async function deletePerRoomCup(id) {
  if (!confirm('تأكيد حذف الكأس؟')) return;
  try { await apiFetch(`/admin-dashboard/rewards/room-cups/${id}`, 'DELETE'); await loadPerRoomCups(); }
  catch (e) { showToast(e.message); }
}

async function loadRewards() {
  loadPerRoomCups().catch(e => showToast(e.message));
  loadRoomCupClaims().catch(e => showToast(e.message));
  const [win, cup, sup] = await Promise.all([
    apiFetch("/admin-dashboard/rewards/room-support-window"),
    apiFetch("/admin-dashboard/rewards/room-cup"),
    apiFetch("/admin-dashboard/rewards/supporters"),
  ]);

  document.getElementById("rw_window").value = win?.data?.hours ?? 0;

  const cupBody = document.querySelector("#roomCupRewardsTable tbody");
  const cupRows = cup?.data ?? [];
  cupBody.innerHTML = cupRows.length
    ? cupRows.map(r => `
      <tr>
        <td><strong>${num(r.thresholdCoins)}</strong> كوينز</td>
        <td>${num(r.rewardCoins)} كوينز</td>
        <td><button class="btn btn-outline btn-sm" onclick="deleteRoomCupReward(${r.id})">حذف</button></td>
      </tr>`).join("")
    : `<tr><td colspan="3" class="cell-muted">لا توجد درجات بعد</td></tr>`;

  const supBody = document.querySelector("#supporterRewardsTable tbody");
  const supRows = sup?.data ?? [];
  supBody.innerHTML = supRows.length
    ? supRows.map(r => `
      <tr>
        <td><strong>${num(r.targetCoins)}</strong> كوينز</td>
        <td>${num(r.rewardCoins)} كوينز</td>
        <td>${r.roomId ? `#${r.roomId}` : "كل الغرف"}</td>
        <td><button class="btn btn-outline btn-sm" onclick="deleteSupporterReward(${r.id})">حذف</button></td>
      </tr>`).join("")
    : `<tr><td colspan="4" class="cell-muted">لا توجد درجات بعد</td></tr>`;
}

async function saveRoomSupportWindow() {
  const hours = Number(document.getElementById("rw_window").value);
  if (!Number.isFinite(hours) || hours < 0) return showToast("❌ أدخل عدد ساعات صحيح");
  await apiFetch("/admin-dashboard/rewards/room-support-window", "POST", { hours });
  showToast("✅ تم الحفظ");
  loadRewards().catch(() => {});
}

async function saveRoomCupReward() {
  const thresholdCoins = Number(document.getElementById("rcr_threshold").value);
  const rewardCoins    = Number(document.getElementById("rcr_reward").value);
  if (!(thresholdCoins > 0) || !(rewardCoins > 0)) return showToast("❌ أدخل أرقاماً موجبة");
  // Locked while saving: repeated presses created duplicate rungs that each paid.
  const btn = document.getElementById("rcr_save");
  if (btn?.disabled) return;
  if (btn) btn.disabled = true;
  try {
    await apiFetch("/admin-dashboard/rewards/room-cup", "POST", { thresholdCoins, rewardCoins });
    document.getElementById("rcr_threshold").value = "";
    document.getElementById("rcr_reward").value = "";
    showToast("✅ تمت إضافة الدرجة");
    loadRewards().catch(() => {});
  } catch (e) {
    showToast("❌ " + (e?.message || "تعذر الحفظ"));
  } finally {
    if (btn) btn.disabled = false;
  }
}

async function deleteRoomCupReward(id) {
  await apiFetch(`/admin-dashboard/rewards/room-cup/${id}`, "DELETE");
  showToast("✅ تم الحذف");
  loadRewards().catch(() => {});
}

async function saveSupporterReward() {
  const targetCoins = Number(document.getElementById("sr_target").value);
  const rewardCoins = Number(document.getElementById("sr_reward").value);
  const roomRaw     = document.getElementById("sr_room").value;
  if (!(targetCoins > 0) || !(rewardCoins > 0)) return showToast("❌ أدخل أرقاماً موجبة");
  await apiFetch("/admin-dashboard/rewards/supporters", "POST", {
    targetCoins, rewardCoins, roomId: roomRaw === "" ? null : Number(roomRaw),
  });
  document.getElementById("sr_target").value = "";
  document.getElementById("sr_reward").value = "";
  document.getElementById("sr_room").value = "";
  showToast("✅ تمت إضافة الدرجة");
  loadRewards().catch(() => {});
}

async function deleteSupporterReward(id) {
  await apiFetch(`/admin-dashboard/rewards/supporters/${id}`, "DELETE");
  showToast("✅ تم الحذف");
  loadRewards().catch(() => {});
}

// ============================================================
// G3(d) — لوحة تحكم الألعاب
// ============================================================

const GAME_LABELS = {
  "crash": "طيّار",
  "plinko": "بلينكو",
  "crazy-wheel": "عجلة الحظ",
  "greedy-cat": "القط الجشع",
  "neon-fortune": "نيون فورتشن",
  "yummy": "يمي — YUMMY",
  "fruitwheel": "عجلة الفواكه — FRUIT WHEEL",
  "roulette": "الروليت — ROULETTE",
  "carwheel": "عجلة السيارات — CAR WHEEL",
  "fruit-jackpot": "جاكبوت الفواكه",
  "aetherfall": "أثيرفول",
  "asterion": "أستيريون",
  "olympus": "أوليمبوس",
  "boxing": "الملاكمة",
  "dice": "نرد المهارة",
  "wheel": "عجلة المهارة",
};

async function loadGamesConfig() {
  const res = await apiFetch("/admin-dashboard/games");
  const rows = res?.data ?? [];
  const body = document.querySelector("#gamesTable tbody");
  body.innerHTML = rows.map(g => `
    <tr>
      <td><strong>${escapeHtml(GAME_LABELS[g.game] || g.game)}</strong><div class="cell-muted">${escapeHtml(g.game)}</div></td>
      <td>
        <select id="gc_en_${g.game}" class="form-input form-input--sm">
          <option value="1" ${g.enabled ? "selected" : ""}>تعمل</option>
          <option value="0" ${g.enabled ? "" : "selected"}>متوقفة</option>
        </select>
      </td>
      <td><input id="gc_min_${g.game}" type="number" min="0" class="form-input form-input--sm"
                 value="${g.minBet == null ? "" : g.minBet}" placeholder="الأصلي" /></td>
      <td><input id="gc_max_${g.game}" type="number" min="0" class="form-input form-input--sm"
                 value="${g.maxBet == null ? "" : g.maxBet}" placeholder="الأصلي" /></td>
      <td><button class="btn btn-primary btn-sm" onclick="saveGameConfig('${g.game}')">حفظ</button></td>
    </tr>`).join("");
  loadHalalGames().catch(e => showToast("خطأ: " + e.message));
}

async function loadHalalGames() {
  const res = await apiFetch("/admin-dashboard/games-halal");
  const s = res?.data?.settings ?? {};
  const t = res?.data?.today ?? {};
  document.getElementById("halal_budget").value = s.dailyPrizeBudget ?? "";
  document.getElementById("halal_cap").value = s.perUserDailyPrizeCap ?? "";
  document.getElementById("halal_xp").value = s.xpPerCoin ?? "";
  const n = (v) => Number(v || 0).toLocaleString("en-US");
  document.getElementById("halalToday").innerHTML =
    `النهارده (${escapeHtml(t.day || "")}): مدفوع كمقابل XP <strong>${n(t.stakes)}</strong> كوينز (${n(t.stakeCount)} مرة) · ` +
    `جوائز اتصرفت <strong>${n(t.prizesPaid)}</strong> من <strong>${n(s.dailyPrizeBudget)}</strong> · ` +
    `محجوز لجولات شغالة ${n(t.reservedNow)}`;
}

async function saveHalalGames() {
  await apiFetch("/admin-dashboard/games-halal", "POST", {
    dailyPrizeBudget: document.getElementById("halal_budget").value,
    perUserDailyPrizeCap: document.getElementById("halal_cap").value,
    xpPerCoin: document.getElementById("halal_xp").value,
  });
  showToast("✅ تم الحفظ");
  loadHalalGames().catch(() => {});
}

// RTP per game per day: a table of totals and an SVG bar chart of one game's
// days (bars = RTP %, dashed red = 100%, green = target). No chart library:
// the dashboard has to stay light on a phone.
let gamesRtpData = null;
async function loadGamesRtp() {
  const days = document.getElementById("rtpDays")?.value || 14;
  const res = await apiFetch(`/admin-dashboard/games-rtp?days=${encodeURIComponent(days)}`);
  gamesRtpData = res?.data ?? null;
  const select = document.getElementById("rtpGame");
  if (select && gamesRtpData) {
    const current = select.value;
    select.innerHTML = gamesRtpData.games.map(g =>
      `<option value="${escapeHtml(g.game)}">${escapeHtml(GAME_LABELS[g.game] || g.game)}</option>`).join("");
    if (gamesRtpData.games.some(g => g.game === current)) select.value = current;
    else if (gamesRtpData.games.some(g => g.game === "yummy")) select.value = "yummy";
  }
  renderGamesRtp();
}

function renderGamesRtp() {
  const data = gamesRtpData;
  const body = document.querySelector("#gamesRtpTable tbody");
  const chart = document.getElementById("gamesRtpChart");
  if (!data || !body || !chart) return;
  const n = (v) => Number(v || 0).toLocaleString("en-US");
  const pct = (v) => v == null ? "—" : (v * 100).toFixed(1) + "%";
  body.innerHTML = data.games.map(g => `
    <tr><td><strong>${escapeHtml(GAME_LABELS[g.game] || g.game)}</strong></td>
    <td>${n(g.stakes)}</td><td>${n(g.prizes)}</td><td>${n(g.rounds)}</td>
    <td style="color:${g.rtp != null && g.rtp > 1 ? "#e5373f" : "inherit"}">${pct(g.rtp)}</td></tr>`).join("")
    || `<tr><td colspan="5" class="cell-muted">لا توجد جولات في الفترة</td></tr>`;
  const game = data.games.find(g => g.game === document.getElementById("rtpGame")?.value) || data.games[0];
  if (!game) { chart.innerHTML = ""; return; }
  const W = Math.max(320, data.days.length * 34), H = 190, pad = 28;
  const max = Math.max(1.2, ...game.daily.map(d => d.rtp || 0));
  const y = (v) => H - pad - (v / max) * (H - pad * 2);
  const bw = (W - pad * 2) / data.days.length;
  const bars = game.daily.map((d, i) => {
    const x = pad + i * bw + bw * .15, top = y(d.rtp || 0);
    const color = d.rtp == null ? "#ccc" : d.rtp > 1 ? "#e5373f" : d.rtp > 0.85 ? "#ff9a25" : "#1e7bff";
    return `<rect x="${x.toFixed(1)}" y="${top.toFixed(1)}" width="${(bw * .7).toFixed(1)}" height="${(H - pad - top).toFixed(1)}" rx="3" fill="${color}">
      <title>${escapeHtml(d.day)} · ${pct(d.rtp)} · لعب ${n(d.stakes)} · مكاسب ${n(d.prizes)}</title></rect>
      <text x="${(x + bw * .35).toFixed(1)}" y="${H - 8}" font-size="9" text-anchor="middle" fill="#888">${escapeHtml(d.day.slice(5))}</text>`;
  }).join("");
  const target = game.targetRtp != null
    ? `<line x1="${pad}" x2="${W - pad}" y1="${y(game.targetRtp)}" y2="${y(game.targetRtp)}" stroke="#00b386" stroke-width="1.5"/>
       <text x="${W - pad}" y="${y(game.targetRtp) - 4}" font-size="10" text-anchor="end" fill="#00b386">المستهدف ${pct(game.targetRtp)}</text>` : "";
  chart.innerHTML = `<svg width="${W}" height="${H}" viewBox="0 0 ${W} ${H}" role="img" aria-label="RTP">
    ${bars}
    <line x1="${pad}" x2="${W - pad}" y1="${y(1)}" y2="${y(1)}" stroke="#e5373f" stroke-dasharray="4 4"/>
    <text x="${pad}" y="${y(1) - 4}" font-size="10" fill="#e5373f">100%</text>${target}
    <line x1="${pad}" x2="${W - pad}" y1="${H - pad}" y2="${H - pad}" stroke="#bbb"/></svg>`;
}

async function saveGameConfig(game) {
  const enabled = document.getElementById(`gc_en_${game}`).value === "1";
  // Empty string is sent through deliberately — the API reads it as "clear the
  // override and go back to the game's own built-in limit", which is different
  // from 0.
  const minBet = document.getElementById(`gc_min_${game}`).value;
  const maxBet = document.getElementById(`gc_max_${game}`).value;
  await apiFetch(`/admin-dashboard/games/${game}`, "POST", { enabled, minBet, maxBet });
  showToast("✅ تم الحفظ");
  loadGamesConfig().catch(() => {});
}

// ============================================================
// F3 / F4 / C16 / C18 / B13 / B14 — الرسائل والحظر
// ============================================================

async function loadModeration() {
  const [bans, gates] = await Promise.all([
    apiFetch("/admin-dashboard/device-bans"),
    apiFetch("/admin-dashboard/gates"),
  ]);

  document.getElementById("gate_visitors").value    = gates?.data?.visitorsMinLevel ?? 0;
  document.getElementById("gate_image_vip").value   = gates?.data?.messageImageMinVip ?? 0;
  document.getElementById("gate_room_image_vip").value = gates?.data?.roomImageMinVip ?? 0;
  if (document.getElementById("gate_image_level")) document.getElementById("gate_image_level").value = gates?.data?.messageImageMinLevel ?? 0;
  if (document.getElementById("gate_image_level_kind")) document.getElementById("gate_image_level_kind").value = gates?.data?.gate_image_level_kind ?? "supporter";
  if (document.getElementById("gate_room_image_level")) document.getElementById("gate_room_image_level").value = gates?.data?.roomImageMinLevel ?? 0;
  if (document.getElementById("gate_image_gift_mode")) document.getElementById("gate_image_gift_mode").value = gates?.data?.imageGiftMode ?? "lock";
  if (document.getElementById("gate_anim_room_vip")) document.getElementById("gate_anim_room_vip").value = gates?.data?.animatedRoomImageMinVip ?? "";

  const rows = bans?.data ?? [];
  const body = document.querySelector("#deviceBansTable tbody");
  body.innerHTML = rows.length
    ? rows.map(b => `
      <tr>
        <td>${escapeHtml(b.deviceId || "—")}</td>
        <td>${escapeHtml(b.ipAddress || "—")}</td>
        <td>${escapeHtml(b.reason || "—")}</td>
        <td>${b.expiresAt ? fmtDate(b.expiresAt) : "أبدي"}</td>
        <td><button class="btn btn-outline btn-sm" onclick="deleteDeviceBan(${b.id})">رفع الحظر</button></td>
      </tr>`).join("")
    : `<tr><td colspan="5" class="cell-muted">لا يوجد حظر مسجّل</td></tr>`;
}

async function sendAdminMessage() {
  const target = document.getElementById("msg_target").value.trim() || "all";
  const title  = document.getElementById("msg_title").value.trim();
  const body   = document.getElementById("msg_body").value.trim();
  if (!title || !body) return showToast("❌ اكتب العنوان والنص");

  if (target === "all" && !confirm("إرسال هذه الرسالة لكل المستخدمين؟")) return;

  const res = await apiFetch("/admin-dashboard/messages", "POST", { target, title, body });
  document.getElementById("msg_title").value = "";
  document.getElementById("msg_body").value = "";
  showToast(`✅ تم الإرسال إلى ${num(res?.data?.sent ?? 0)} مستخدم`);
}

// F4 — ban straight from the user row. The moderation form still exists for a
// device id learned some other way; this is for the ordinary case, where the
// admin is looking at the account that misbehaved and wants the handset behind
// it gone. Prefilling the form rather than banning outright keeps the reason
// and the duration a deliberate choice.
async function banDeviceOf(deviceId, ipAddress) {
  navigate("moderation");
  await loadModeration().catch(() => {});
  const dev = document.getElementById("db_device");
  const ip  = document.getElementById("db_ip");
  // A dotted id is Android's firmware build id (apps up to 1.0.34), shared by
  // every phone of that model — the server refuses it, so do not offer it.
  const realId = deviceId && !deviceId.includes(".") ? deviceId : "";
  if (dev) dev.value = realId;
  // The IP is never prefilled: a mobile network puts many users behind one IP,
  // so an IP ban is only ever typed in on purpose. It is shown as a hint.
  if (ip) {
    ip.value = "";
    ip.placeholder = ipAddress
      ? `عنوان IP (آخر IP: ${ipAddress} — يحظر كل من على نفس الشبكة)`
      : "عنوان IP";
  }
  (document.getElementById("db_reason") || {}).focus?.();
  showToast(realId
    ? "تم ملء معرّف الجهاز — أكمل السبب والمدة"
    : "⚠️ هذا المستخدم على نسخة قديمة بلا معرّف جهاز حقيقي — استخدم حظر الحساب");
}

async function createDeviceBan() {
  const deviceId  = document.getElementById("db_device").value.trim();
  const ipAddress = document.getElementById("db_ip").value.trim();
  const reason    = document.getElementById("db_reason").value.trim();
  const days      = Number(document.getElementById("db_days").value || 0);
  if (!deviceId && !ipAddress) return showToast("❌ أدخل معرّف جهاز أو IP");

  await apiFetch("/admin-dashboard/device-bans", "POST", { deviceId, ipAddress, reason, days });
  document.getElementById("db_device").value = "";
  document.getElementById("db_ip").value = "";
  document.getElementById("db_reason").value = "";
  document.getElementById("db_days").value = "";
  showToast("✅ تم الحظر");
  loadModeration().catch(() => {});
}

async function deleteDeviceBan(id) {
  await apiFetch(`/admin-dashboard/device-bans/${id}`, "DELETE");
  showToast("✅ تم رفع الحظر");
  loadModeration().catch(() => {});
}

async function saveGates() {
  const visitorsMinLevel   = Number(document.getElementById("gate_visitors").value || 0);
  const messageImageMinVip = Number(document.getElementById("gate_image_vip").value || 0);
  const roomImageMinVip    = Number(document.getElementById("gate_room_image_vip").value || 0);
  const imageGiftMode = document.getElementById("gate_image_gift_mode")?.value || "lock";
  const animatedRoomImageMinVip = document.getElementById("gate_anim_room_vip")?.value ?? "";
  const messageImageMinLevel = Number(document.getElementById("gate_image_level")?.value || 0);
  const gate_image_level_kind = document.getElementById("gate_image_level_kind")?.value || "supporter";
  const roomImageMinLevel = Number(document.getElementById("gate_room_image_level")?.value || 0);
  await apiFetch("/admin-dashboard/gates", "POST", { visitorsMinLevel, messageImageMinVip, roomImageMinVip, imageGiftMode, animatedRoomImageMinVip, messageImageMinLevel, roomImageMinLevel, gate_image_level_kind });
  showToast("✅ تم الحفظ");
}

async function adjustUserTarget() {
  const id     = Number(document.getElementById("ut_user").value);
  const amount = Number(document.getElementById("ut_amount").value);
  if (!(id > 0)) return showToast("❌ أدخل رقم المستخدم");
  if (!Number.isFinite(amount) || amount === 0) return showToast("❌ أدخل كمية غير صفرية");

  const res = await apiFetch(`/admin-dashboard/users/${id}/target-adjust`, "POST", { amountCoins: amount });
  document.getElementById("ut_amount").value = "";
  showToast(`✅ ${res?.data?.name ?? ""} — التارجيت الآن ${num(res?.data?.earnedCoins)}`);
}

async function loadUserCharges() {
  const id = Number(document.getElementById("ut_user").value);
  if (!(id > 0)) return showToast("❌ أدخل رقم المستخدم");

  const res  = await apiFetch(`/admin-dashboard/users/${id}/charges`);
  const d    = res?.data ?? {};
  const rows = d.charges ?? [];
  const body = document.querySelector("#userChargesTable tbody");

  body.innerHTML = rows.length
    ? rows.map(c => `
      <tr>
        <td>${fmtDate(c.createdAt)}</td>
        <td><strong>${num(c.amountCoins)}</strong></td>
        <td>${c.from ? `${escapeHtml(c.from.name || "")} <span class="cell-muted">#${c.from.displayId ?? c.from.id}</span>` : "—"}</td>
        <td>${c.agency ? escapeHtml(c.agency.agencyName || "") : "—"}</td>
      </tr>`).join("")
    : `<tr><td colspan="4" class="cell-muted">لا توجد شحنات</td></tr>`;

  document.getElementById("userChargesMeta").textContent =
    `${escapeHtml(d.user?.name ?? "")} — ${num(d.count)} شحنة بإجمالي ${num(d.totalCoins)} كوينز`;
}

// ============================================================
// هدايا الحظ — pool, tiers, rolls
// ============================================================

const LUCKY_MULTIPLIERS = [5, 10, 20, 50, 100, 200, 300, 500];

async function loadLucky() {
  const res = await apiFetch("/admin-dashboard/lucky");
  const d = res?.data;
  if (!d) return;

  const winRate = d.stats.rolls ? Math.round((100 * d.stats.wins) / d.stats.rolls) : 0;
  document.getElementById("luckyStats").innerHTML = [
    ["رصيد الصندوق", num(d.pool.balance)],
    ["دخل الصندوق", num(d.pool.totalIn)],
    ["خرج من الصندوق", num(d.pool.totalOut)],
    ["رميات", num(d.stats.rolls)],
    ["نسبة الكسب", winRate + "%"],
    ["للمضيفين", num(d.stats.hostCoins)],
  ].map(([k, v]) => `<div class="stat-card"><div class="stat-label">${k}</div><div class="stat-value">${v}</div></div>`).join("");

  const byMult = new Map((d.tiers || []).map(t => [t.multiplier, t]));
  document.querySelector("#luckyTiersTable tbody").innerHTML = LUCKY_MULTIPLIERS.map(m => {
    const t = byMult.get(m) || { multiplier: m, weightBp: 0, minPoolCoins: 0, isActive: false };
    return `<tr data-mult="${m}">
      <td><strong>×${m}</strong></td>
      <td><input type="number" min="0" max="10000" class="form-input lk-w" value="${t.weightBp}" style="width:110px"></td>
      <td class="lk-pct">${(t.weightBp / 100).toFixed(2)}%</td>
      <td><input type="number" min="0" class="form-input lk-min" value="${t.minPoolCoins}" style="width:140px"></td>
      <td><input type="checkbox" class="lk-on" ${t.isActive ? "checked" : ""}></td>
    </tr>`;
  }).join("");
  document.querySelectorAll("#luckyTiersTable .lk-w").forEach(el => el.addEventListener("input", () => {
    el.closest("tr").querySelector(".lk-pct").textContent = (Number(el.value || 0) / 100).toFixed(2) + "%";
    renderLuckyAnalysis();
  }));
  document.querySelectorAll("#luckyTiersTable .lk-on").forEach(el => el.addEventListener("change", renderLuckyAnalysis));

  document.getElementById("lucky_host_bp").value  = d.settings.hostShareBp;
  document.getElementById("lucky_bcast_min").value = d.settings.broadcastMin;
  document.getElementById("lucky_host_bp").addEventListener("input", renderLuckyAnalysis);
  renderLuckyAnalysis();

  document.querySelector("#luckyWinnersTable tbody").innerHTML = (d.topWinners || []).map(w =>
    `<tr><td>${w.name ?? "—"} <span class="muted">#${w.displayId ?? w.userId}</span></td><td>${num(w.rolls)}</td><td>${num(w.spent)}</td><td>${num(w.won)}</td><td>${num(w.won - w.spent)}</td></tr>`
  ).join("") || `<tr><td colspan="5" class="muted">لا يوجد بعد</td></tr>`;

  document.querySelector("#luckyRollsTable tbody").innerHTML = (d.recent || []).map(r =>
    `<tr><td>${r.id}</td><td>${new Date(r.createdAt).toLocaleString("ar-EG")}</td><td>${r.senderName ?? r.senderId}</td><td>${r.recipientName ?? r.recipientId}</td><td>${num(r.giftCoins)}</td><td>${num(r.hostCoins)}</td><td>${r.multiplier ? "×" + r.multiplier : "خسر"}</td><td>${num(r.payoutCoins)}</td><td>${num(r.poolAfter)}</td></tr>`
  ).join("") || `<tr><td colspan="9" class="muted">لا رميات بعد</td></tr>`;
}

function readLuckyTiers() {
  return [...document.querySelectorAll("#luckyTiersTable tr[data-mult]")].map(tr => ({
    multiplier: Number(tr.dataset.mult),
    weightBp: Number(tr.querySelector(".lk-w").value || 0),
    minPoolCoins: Number(tr.querySelector(".lk-min").value || 0),
    isActive: tr.querySelector(".lk-on").checked,
  }));
}

// Same arithmetic as analyzeTiers on the server, so the admin sees the verdict
// before saving — the server still has the final say.
function renderLuckyAnalysis() {
  const tiers = readLuckyTiers().filter(t => t.isActive);
  const share = Number(document.getElementById("lucky_host_bp").value || 1000) / 10000;
  const total = tiers.reduce((a, t) => a + t.weightBp, 0);
  const em = tiers.reduce((a, t) => a + (t.multiplier * t.weightBp) / 10000, 0);
  const back = em * share, intake = 1 - share - back;
  const el = document.getElementById("luckyAnalysis");
  const ok = total <= 10000 && intake >= 0;
  el.style.color = ok ? "#16a34a" : "#dc2626";
  el.textContent = ok
    ? `نسبة الكسب ${(total / 100).toFixed(1)}% · متوسط المضاعف ${em.toFixed(2)} · يرجع للداعم ${(back * 100).toFixed(1)}% · للمضيف ${(share * 100).toFixed(0)}% · يبقى في الصندوق ${(intake * 100).toFixed(1)}% ✔`
    : (total > 10000 ? "مجموع الاحتمالات أكبر من 100%" : `الجدول ده يدفع ${(-intake * 100).toFixed(1)}% أكتر مما يدخل — البرنامج هيمول المكاسب ✖`);
  return ok;
}

async function saveLuckyTiers() {
  if (!renderLuckyAnalysis()) return showToast("❌ الجدول غير صالح — راجع التحليل تحت الجدول");
  const body = {
    tiers: readLuckyTiers(),
    hostShareBp: Number(document.getElementById("lucky_host_bp").value || 1000),
    broadcastMinMultiplier: Number(document.getElementById("lucky_bcast_min").value || 10),
  };
  try {
    await apiFetch("/admin-dashboard/lucky/tiers", "POST", body);
  } catch (e) {
    return showToast("❌ " + (e?.message || "فشل الحفظ"));
  }
  showToast("✅ تم حفظ جدول المضاعفات");
  loadLucky().catch(() => {});
}

async function luckyTopUp() {
  const amount = Number(document.getElementById("lucky_topup").value);
  if (!(amount > 0)) return showToast("❌ أدخل كمية أكبر من صفر");
  if (!confirm(`إضافة ${num(amount)} كوينز لصندوق الحظ؟ (لا يمكن سحبها بعد كده)`)) return;
  let res;
  try {
    res = await apiFetch("/admin-dashboard/lucky/topup", "POST", { amountCoins: amount });
  } catch (e) {
    return showToast("❌ " + (e?.message || "فشل"));
  }
  document.getElementById("lucky_topup").value = "";
  showToast(`✅ الصندوق الآن ${num(res?.data?.balance)}`);
  loadLucky().catch(() => {});
}

// Exposed for the inline onclick handlers in admin-dashboard.html.
Object.assign(window, {
  loadLucky, saveLuckyTiers, luckyTopUp,
  loadRewards, saveRoomSupportWindow,
  saveRoomCupReward, deleteRoomCupReward, loadRoomCupClaims,
  saveSupporterReward, deleteSupporterReward,
  loadGamesConfig, saveGameConfig, loadHalalGames, saveHalalGames, loadGamesRtp, renderGamesRtp,
  loadModeration, sendAdminMessage,
  createDeviceBan, deleteDeviceBan,
  saveGates, adjustUserTarget, loadUserCharges,
});

// ============================================================
// CP — العلاقة (couple pairing) panel — /admin-dashboard/cp/*
// Not the old "قوة الحساب" cp_per_coin setting in الإعدادات.
// ============================================================
let cpCurrentUserId = null;     // row id of the user shown in "بيانات CP لمستخدم"
let cpCurrentLocked = false;     // real CP lock state of that user
let cpAuditLastId = null;       // pagination cursor for سجل العمليات

const CP_UNLOCK_SOURCE_LABELS = {
  legacy:      "قديم (كان عنده CP قبل النظام)",
  free_policy: "مجاني (سياسة النظام)",
  fee_policy:  "دفع رسوم (سياسة النظام)",
  grant_free:  "صلاحية مجانية",
  grant_fee:   "صلاحية برسوم",
  admin:       "فتحه مسؤول",
};

const CP_LEVEL_BASIS_LABELS = { days: "بالأيام", coins: "بالكوينز", override: "مثبّت" };

const AUDIT_ACTION_LABELS = {
  CP_POLICY_UPDATE: "تعديل سياسة CP",
  CP_GRANT_FREE:    "منح فتح CP مجانًا",
  CP_GRANT_FEE:     "منح فتح CP برسوم",
  CP_GRANT_REVOKE:  "سحب صلاحية CP",
  CP_UNLOCK_ADMIN:  "فتح CP بواسطة مسؤول",
  CP_LOCK_ADMIN:    "قفل CP",
  CP_USER_LOCK:     "قفل CP حقيقي للمستخدم",
  CP_USER_UNLOCK:   "فك قفل CP للمستخدم",
  CP_PAIR_LINK:     "ربط اتنين CP",
  CP_FEATURED_SET:  "تغيير المستخدم الظاهر",
  CP_PAIR_UPDATE:   "تعديل زوج CP",
  CP_PAIR_DELETE:   "فك زوج CP",
  CP_GIFT_UPDATE:   "تعديل هدية CP",
  BG_CREATE:        "إضافة خلفية",
  BG_UPDATE:        "تعديل خلفية",
  BG_DELETE:        "حذف خلفية",
  BG_GRANT:         "منح خلفية",
  BG_REVOKE:        "سحب خلفية",
};

const cpUserLabel = (u) => u
  ? `${escapeHtml(u.name || "")} <span class="cell-muted">#${escapeHtml(u.displayId ?? u.id)}</span>`
  : "—";

const cpVal = (id) => document.getElementById(id)?.value.trim() ?? "";

// openConfirmModal as a promise: true on "yes", false when the modal closes any other way.
function cpConfirm(title, text) {
  return new Promise((resolve) => {
    let done = false;
    openConfirmModal(title, text, () => { done = true; resolve(true); });
    const modal = document.getElementById("confirmModal");
    const obs = new MutationObserver(() => {
      if (modal.classList.contains("hidden")) { obs.disconnect(); if (!done) resolve(false); }
    });
    obs.observe(modal, { attributes: true, attributeFilter: ["class"] });
  });
}

async function loadCpPanel() {
  await Promise.all([loadCpPolicy(), loadCpGrants(), loadCpGifts(), loadCpAudit()]);
  if (cpCurrentUserId) await loadCpUser(cpCurrentUserId);
}

// ---- 1. System policy ----
async function loadCpPolicy() {
  const p = (await apiFetch("/admin-dashboard/cp/policy"))?.data ?? {};
  document.getElementById("cpPolicyMode").value = p.unlockMode === "fee" ? "fee" : "free";
  document.getElementById("cpPolicyFee").value = p.unlockFeeCoins ?? 0;
  document.getElementById("cpPolicyAcceptFee").value = p.acceptFeeCoins ?? 0;
  document.getElementById("cpPolicyStep").value = p.levelStepCoins ?? 0;
  document.getElementById("cpPolicyMax").value = p.levelMax ?? 5;
  document.getElementById("cpPolicyNames").value = (p.levelNames || []).join(", ");
  cpSyncPolicyFee();
}

function cpSyncPolicyFee() {
  document.getElementById("cpPolicyFee").disabled = document.getElementById("cpPolicyMode").value !== "fee";
}

async function saveCpPolicy() {
  const unlockMode = document.getElementById("cpPolicyMode").value;
  const unlockFeeCoins = Number(cpVal("cpPolicyFee") || 0);
  if (unlockMode === "fee" && !(unlockFeeCoins > 0)) return showToast("حدد رسوم الفتح (أكبر من صفر)");
  const body = {
    unlockMode,
    unlockFeeCoins,
    acceptFeeCoins: Number(cpVal("cpPolicyAcceptFee") || 0),
    levelStepCoins: Number(cpVal("cpPolicyStep") || 0),
    levelMax: Number(cpVal("cpPolicyMax") || 5),
    levelNames: cpVal("cpPolicyNames"),
  };
  const msg = unlockMode === "fee"
    ? `أي مستخدم لسه ما فتحش CP هيدفع ${num(unlockFeeCoins)} كوينز قبل أول دعوة. متأكد؟`
    : "فتح CP هيبقى مجاني لكل المستخدمين (إلا اللي ليهم صلاحية خاصة). متأكد؟";
  if (!(await cpConfirm("حفظ سياسة CP", msg))) return;
  try {
    await apiFetch("/admin-dashboard/cp/policy", "PATCH", body);
    showToast("✓ تم حفظ السياسة");
    await Promise.all([loadCpPolicy(), loadCpAudit()]);
  } catch (e) { showToast("خطأ: " + e.message); }
}

// ---- 2. Per-user grants ----
function cpSyncGrantFee() {
  const fee = document.getElementById("cpGrantFee");
  fee.disabled = document.getElementById("cpGrantMode").value !== "FEE";
  if (fee.disabled) fee.value = "";
}

async function loadCpGrants() {
  const rows = (await apiFetch("/admin-dashboard/cp/grants"))?.data ?? [];
  const body = document.querySelector("#cpGrantsTable tbody");
  body.innerHTML = rows.length
    ? rows.map((g) => `
      <tr>
        <td>${cpUserLabel(g.user)}</td>
        <td>${g.mode === "FEE" ? '<span class="badge badge-pending">برسوم</span>' : '<span class="badge badge-approved">مجاني</span>'}</td>
        <td>${g.mode === "FEE" ? num(g.feeCoins) : "—"}</td>
        <td>${escapeHtml(g.note || "") || "—"}</td>
        <td>${cpUserLabel(g.grantedBy)}</td>
        <td>${fmtDate(g.grantedAt)}</td>
        <td class="td-actions">
          <button class="btn btn-sm btn-outline" onclick="loadCpUser(${Number(g.userId)})">عرض</button>
          <button class="btn btn-sm btn-bad" onclick="revokeCpPermission(${Number(g.userId)})">سحب</button>
        </td>
      </tr>`).join("")
    : `<tr><td colspan="7" class="cell-muted">لا توجد صلاحيات خاصة — الكل على سياسة النظام</td></tr>`;
}

async function grantCpPermission() {
  const displayId = cpVal("cpGrantUser");
  const mode = document.getElementById("cpGrantMode").value;
  const feeCoins = Number(cpVal("cpGrantFee") || 0);
  if (!displayId) return showToast("اكتب رقم المستخدم");
  if (mode === "FEE" && !(feeCoins > 0)) return showToast("حدد الرسوم (أكبر من صفر)");
  try {
    const d = (await apiFetch("/admin-dashboard/cp/grants", "POST", {
      displayId, mode, feeCoins: mode === "FEE" ? feeCoins : undefined, note: cpVal("cpGrantNote") || undefined,
    }))?.data;
    showToast(`✓ تم منح الصلاحية لـ ${d?.user?.name ?? displayId}`);
    document.getElementById("cpGrantUser").value = "";
    document.getElementById("cpGrantNote").value = "";
    await Promise.all([loadCpGrants(), loadCpAudit()]);
    if (d?.user?.id && d.user.id === cpCurrentUserId) await loadCpUser(cpCurrentUserId);
  } catch (e) { showToast("خطأ: " + e.message); }
}

async function revokeCpPermission(userId) {
  if (!(await cpConfirm("سحب الصلاحية", "المستخدم هيرجع لسياسة النظام. لو كان فتح CP بالفعل هيفضل مفتوح. متأكد؟"))) return;
  try {
    await apiFetch(`/admin-dashboard/cp/grants/${userId}?by=id`, "DELETE");
    showToast("✓ تم سحب الصلاحية");
    await Promise.all([loadCpGrants(), loadCpAudit()]);
    if (userId === cpCurrentUserId) await loadCpUser(cpCurrentUserId);
  } catch (e) { showToast("خطأ: " + e.message); }
}

// ---- 3. One user's CP data ----
// `rowId` is passed when coming from a table (internal id); otherwise the
// admin typed a Display ID into the search box.
async function loadCpUser(rowId) {
  const byRow = Number.isFinite(rowId) && rowId > 0;
  const q = byRow ? String(rowId) : cpVal("cpUserQuery");
  if (!q) return showToast("اكتب رقم المستخدم");
  // Hide the previous user's panel on failure so its buttons can't act on the wrong person.
  const clear = () => { cpCurrentUserId = null; document.getElementById("cpUserBox").style.display = "none"; };
  let d;
  try {
    d = (await apiFetch(`/admin-dashboard/cp/users/${encodeURIComponent(q)}${byRow ? "?by=id" : ""}`))?.data;
  } catch (e) { clear(); return showToast("خطأ: " + e.message); }
  if (!d?.user) { clear(); return showToast("المستخدم غير موجود"); }
  cpCurrentUserId = d.user.id;
  document.getElementById("cpUserQuery").value = d.user.displayId ?? d.user.id;
  document.getElementById("cpUserBox").style.display = "";

  const u = d.unlock;
  const pol = d.policy || {};
  const polText = pol.mode === "fee" ? `برسوم ${num(pol.feeCoins)} كوينز` : "مجاني";
  const polSrc = pol.policySource === "grant" ? "صلاحية خاصة" : "سياسة النظام";
  const featured = (d.pairs || []).find((p) => p.featured);
  document.getElementById("cpUserSummary").innerHTML = [
    `<span class="badge badge-admin">${cpUserLabel(d.user)}</span>`,
    `<span class="badge">الرصيد: ${num(d.user.coinsBalance)} كوينز</span>`,
    d.cpLocked ? `<span class="badge badge-rejected">CP مقفول (قفل حقيقي)</span>` : "",
    u
      ? `<span class="badge badge-approved">CP مفتوح — ${escapeHtml(CP_UNLOCK_SOURCE_LABELS[u.source] || u.source)}${u.paidCoins ? ` · دفع ${num(u.paidCoins)}` : ""} · ${fmtDate(u.createdAt)}</span>`
      : `<span class="badge badge-rejected">CP مقفول</span>`,
    `<span class="badge">الفتح: ${polText} (${polSrc})</span>`,
    `<span class="badge">الظاهر: ${featured ? cpUserLabel(featured.partner) : "—"}</span>`,
    `<span class="badge">دعوات معلّقة: ${num((d.pendingRequests || []).length)}</span>`,
  ].join(" ");
  document.getElementById("cpUnlockBtn").style.display = u ? "none" : "";
  cpCurrentLocked = !!d.cpLocked;
  const lockBtn = document.getElementById("cpLockBtn");
  lockBtn.style.display = "";
  lockBtn.textContent = cpCurrentLocked ? "فك قفل CP" : "قفل CP";
  lockBtn.className = cpCurrentLocked ? "btn btn-ok" : "btn btn-bad";

  const pairs = d.pairs || [];
  document.querySelector("#cpPairsTable tbody").innerHTML = pairs.length
    ? pairs.map((p) => `
      <tr>
        <td>${cpUserLabel(p.partner)}</td>
        <td>${fmtDate(p.startedAt || p.createdAt).slice(0, 10)}</td>
        <td><input id="cpPairDays_${Number(p.pairId)}" type="number" min="0" step="1" class="form-input form-input--sm" style="width:80px" value="${Number(p.days) || 0}" />
          <button class="btn btn-sm btn-outline" onclick="saveCpPairDays(${Number(p.pairId)})">حفظ الأيام</button></td>
        <td><strong>LV.${num(p.level)}</strong> ${escapeHtml(p.levelName || "")} <span class="cell-muted">${CP_LEVEL_BASIS_LABELS[p.levelBasis] || ""}</span></td>
        <td><input id="cpPairValue_${Number(p.pairId)}" type="number" min="0" class="form-input form-input--sm" style="width:110px" value="${Number(p.cpValue) || 0}" /></td>
        <td><input id="cpPairLevel_${Number(p.pairId)}" type="number" min="1" class="form-input form-input--sm" style="width:90px" placeholder="تلقائي" value="${p.levelOverride == null ? "" : Number(p.levelOverride)}" /></td>
        <td>${p.featured
          ? '<span class="badge badge-approved">الظاهر</span>'
          : `<button class="btn btn-sm btn-outline" onclick="cpSetFeatured(${Number(p.partner.id)})">اجعله الظاهر</button>`}</td>
        <td class="td-actions">
          <button class="btn btn-sm btn-primary" onclick="saveCpPair(${Number(p.pairId)})">حفظ</button>
          <button class="btn btn-sm btn-bad" onclick="deleteCpPair(${Number(p.pairId)})">فك الارتباط</button>
        </td>
      </tr>`).join("")
    : `<tr><td colspan="8" class="cell-muted">لا يوجد ارتباط CP لهذا المستخدم</td></tr>`;

  const log = d.cpGiftLog || [];
  document.querySelector("#cpGiftLogTable tbody").innerHTML = log.length
    ? log.map((e) => `
      <tr>
        <td>${fmtDate(e.createdAt)}</td>
        <td>${cpUserLabel(e.sender)}</td>
        <td>${cpUserLabel(e.recipient)}</td>
        <td>${escapeHtml(e.gift?.nameAr || e.gift?.name || e.gift?.id || "")}</td>
        <td>${num(e.quantity)}</td>
        <td><strong>+${num(e.points)}</strong></td>
        <td>${e.cpValueAfter == null ? "—" : num(e.cpValueAfter)}</td>
        <td class="cell-muted">${e.source === "accept" ? "قبول دعوة" : "هدية لشريك"}</td>
      </tr>`).join("")
    : `<tr><td colspan="8" class="cell-muted">لا توجد هدايا CP مسجّلة</td></tr>`;

  const hist = d.grantHistory || [];
  document.getElementById("cpUserMeta").textContent = hist.length
    ? `تاريخ الصلاحيات: ${hist.map((h) => `${fmtDate(h.createdAt).slice(0, 10)} ${h.action} ${h.mode}${h.mode === "FEE" ? ` ${h.feeCoins}` : ""}`).join(" · ")}`
    : "";
}

async function cpAdminUnlock() {
  if (!cpCurrentUserId) return;
  if (!(await cpConfirm("فتح CP", "هيتفتح CP للمستخدم دلوقتي من غير أي خصم. متأكد؟"))) return;
  try {
    await apiFetch(`/admin-dashboard/cp/users/${cpCurrentUserId}/unlock?by=id`, "POST");
    showToast("✓ تم فتح CP");
    await Promise.all([loadCpUser(cpCurrentUserId), loadCpAudit()]);
  } catch (e) { showToast("خطأ: " + e.message); }
}

// Real CP lock (users.cpLocked): no new CP requests sent, received or accepted.
async function cpAdminLock() {
  if (!cpCurrentUserId) return;
  const unlocking = cpCurrentLocked;
  const ok = await cpConfirm(
    unlocking ? "فك قفل CP" : "قفل CP",
    unlocking
      ? "المستخدم هيقدر يبعت ويستقبل ويقبل CP تاني. متأكد؟"
      : "المستخدم مش هيقدر يبعت ولا يستقبل ولا يقبل CP جديد. الارتباطات الحالية والهدايا بين الشريكين هتفضل شغالة. متأكد؟",
  );
  if (!ok) return;
  try {
    await apiFetch(`/admin-dashboard/cp/users/${cpCurrentUserId}/lock?by=id`, unlocking ? "DELETE" : "POST");
    showToast(unlocking ? "✓ تم فك قفل CP" : "✓ تم قفل CP");
    await Promise.all([loadCpUser(cpCurrentUserId), loadCpAudit()]);
  } catch (e) { showToast("خطأ: " + e.message); }
}

async function saveCpPairDays(pairId) {
  const v = cpVal(`cpPairDays_${pairId}`);
  if (v === "" || !Number.isInteger(Number(v)) || Number(v) < 0) return showToast("عدد الأيام لازم يكون رقم صحيح 0 أو أكتر");
  try {
    await apiFetch(`/admin-dashboard/cp/pairs/${pairId}`, "PATCH", { days: Number(v) });
    showToast("✓ تم تعديل الأيام");
    await Promise.all([loadCpUser(cpCurrentUserId), loadCpAudit()]);
  } catch (e) { showToast("خطأ: " + e.message); }
}

async function cpAdminLink() {
  const userA = cpVal("cpLinkA");
  const userB = cpVal("cpLinkB");
  const days = cpVal("cpLinkDays");
  if (!userA || !userB) return showToast("اكتب رقم الشخصين");
  if (days !== "" && (!Number.isInteger(Number(days)) || Number(days) < 0)) return showToast("عدد الأيام غير صالح");
  if (!(await cpConfirm("ربط اتنين CP", `هيتم ربط ${userA} و ${userB} CP من غير خصم كوينز. متأكد؟`))) return;
  try {
    const r = (await apiFetch("/admin-dashboard/cp/pairs", "POST", { userA, userB, by: "displayId", ...(days !== "" ? { days: Number(days) } : {}) }))?.data;
    showToast("✓ تم الربط" + ((r?.warnings || []).length ? " — تنبيه: " + r.warnings.join("، ") : ""));
    document.getElementById("cpLinkA").value = "";
    document.getElementById("cpLinkB").value = "";
    document.getElementById("cpLinkDays").value = "";
    await loadCpAudit();
    if (cpCurrentUserId) await loadCpUser(cpCurrentUserId);
  } catch (e) { showToast("خطأ: " + e.message); }
}

async function cpSetFeatured(partnerId) {
  if (!cpCurrentUserId) return;
  try {
    await apiFetch(`/admin-dashboard/cp/users/${cpCurrentUserId}/featured?by=id`, "PATCH", { partnerId });
    showToast(partnerId ? "✓ تم تغيير المستخدم الظاهر" : "✓ تم إلغاء المستخدم الظاهر");
    await Promise.all([loadCpUser(cpCurrentUserId), loadCpAudit()]);
  } catch (e) { showToast("خطأ: " + e.message); }
}

const cpClearFeatured = () => cpSetFeatured(null);

async function saveCpPair(pairId) {
  const value = cpVal(`cpPairValue_${pairId}`);
  const level = cpVal(`cpPairLevel_${pairId}`);
  if (value === "" || !(Number(value) >= 0)) return showToast("قيمة CP غير صالحة");
  if (level !== "" && !(Number(level) >= 1)) return showToast("المستوى لازم يكون 1 أو أكتر، أو فاضي = تلقائي");
  try {
    await apiFetch(`/admin-dashboard/cp/pairs/${pairId}`, "PATCH", { cpValue: Number(value), levelOverride: level });
    showToast("✓ تم حفظ الزوج");
    await Promise.all([loadCpUser(cpCurrentUserId), loadCpAudit()]);
  } catch (e) { showToast("خطأ: " + e.message); }
}

async function deleteCpPair(pairId) {
  if (!(await cpConfirm("فك الارتباط", "الارتباط هيتحذف نهائيًا من الطرفين ومستواه وقيمته هيضيعوا. متأكد؟"))) return;
  try {
    await apiFetch(`/admin-dashboard/cp/pairs/${pairId}`, "DELETE");
    showToast("✓ تم فك الارتباط");
    await Promise.all([loadCpUser(cpCurrentUserId), loadCpAudit()]);
  } catch (e) { showToast("خطأ: " + e.message); }
}

// ---- 4. CP gifts ----
async function loadCpGifts() {
  const rows = (await apiFetch("/admin-dashboard/cp/gifts"))?.data ?? [];
  document.querySelector("#cpGiftsTable tbody").innerHTML = rows.length
    ? rows.map((g) => {
      const icon = normalizeGiftImageUrl(g.iconUrl);
      const k = escapeHtml(String(g.id));
      return `
      <tr>
        <td>${icon ? `<img src="${escapeHtml(icon)}" alt="" style="width:36px;height:36px;object-fit:contain" />` : ""}</td>
        <td>${escapeHtml(g.name || "")}</td>
        <td><input data-cp-gift="${k}" data-f="nameAr" class="form-input form-input--sm" style="width:140px" value="${escapeHtml(g.nameAr || "")}" /></td>
        <td><input data-cp-gift="${k}" data-f="coinCost" type="number" min="1" class="form-input form-input--sm" style="width:110px" value="${Number(g.coinCost) || 0}" /></td>
        <td><select data-cp-gift="${k}" data-f="cpRole" class="form-select form-input--sm" style="width:150px">
          <option value="both" ${g.cpActivate !== false && g.cpLevelUp !== false ? "selected" : ""}>تفعيل + رفع المستوى</option>
          <option value="activate" ${g.cpActivate !== false && g.cpLevelUp === false ? "selected" : ""}>تفعيل CP فقط</option>
          <option value="level" ${g.cpActivate === false ? "selected" : ""}>رفع المستوى فقط</option>
        </select></td>
        <td><input data-cp-gift="${k}" data-f="cpLevelPoints" type="number" min="0" class="form-input form-input--sm" style="width:110px" placeholder="= السعر" value="${g.cpLevelPoints == null ? "" : Number(g.cpLevelPoints)}" /></td>
        <td><input data-cp-gift="${k}" data-f="sortOrder" type="number" class="form-input form-input--sm" style="width:80px" value="${Number(g.sortOrder) || 0}" /></td>
        <td><input data-cp-gift="${k}" data-f="isActive" type="checkbox" ${g.isActive ? "checked" : ""} /></td>
        <td><button class="btn btn-sm btn-primary" data-cp-gift-save="${k}">حفظ</button></td>
      </tr>`;
    }).join("")
    : `<tr><td colspan="9" class="cell-muted">لا توجد هدايا في قائمة CP</td></tr>`;
}

// Gift ids are strings — handled by delegation rather than inlined into onclick.
document.getElementById("cpGiftsTable")?.addEventListener("click", async (e) => {
  const id = e.target?.closest?.("[data-cp-gift-save]")?.getAttribute("data-cp-gift-save");
  if (!id) return;
  const field = (f) => [...document.querySelectorAll("#cpGiftsTable [data-cp-gift]")]
    .find((el) => el.getAttribute("data-cp-gift") === id && el.dataset.f === f);
  const coinCost = Number(field("coinCost")?.value || 0);
  if (!(coinCost > 0)) return showToast("سعر الهدية لازم يكون أكبر من صفر");
  const pointsRaw = field("cpLevelPoints")?.value.trim() ?? "";
  if (pointsRaw !== "" && !(Number(pointsRaw) >= 0)) return showToast("رفع مستوى CP لازم يكون صفر أو أكتر، أو فاضي = نفس السعر");
  try {
    await apiFetch(`/admin-dashboard/cp/gifts/${encodeURIComponent(id)}`, "PATCH", {
      coinCost,
      cpLevelPoints: pointsRaw === "" ? null : Number(pointsRaw),
      cpRole: field("cpRole")?.value || "both",
      sortOrder: Number(field("sortOrder")?.value || 0),
      isActive: Boolean(field("isActive")?.checked),
      nameAr: field("nameAr")?.value.trim() || undefined,
    });
    showToast("✓ تم حفظ الهدية");
    await Promise.all([loadCpGifts(), loadCpAudit()]);
  } catch (err) { showToast("خطأ: " + err.message); }
});

// ---- 5. Audit log ----
function cpAuditJson(v) {
  if (v == null) return "—";
  const s = typeof v === "string" ? v : JSON.stringify(v);
  const short = s.length > 90 ? s.slice(0, 90) + "…" : s;
  return `<code title="${escapeHtml(s)}" style="font-size:11px;word-break:break-all">${escapeHtml(short)}</code>`;
}

async function loadCpAudit(more = false) {
  if (!more) cpAuditLastId = null;
  const params = new URLSearchParams({ limit: "50" });
  const action = document.getElementById("cpAuditAction")?.value ?? "CP";
  const user = cpVal("cpAuditUser");
  if (action) params.set("action", action);
  if (user) params.set("userId", user);
  if (more && cpAuditLastId) params.set("before", String(cpAuditLastId));
  const rows = (await apiFetch(`/admin-dashboard/cp/audit?${params}`))?.data ?? [];
  const html = rows.map((r) => `
    <tr>
      <td>${fmtDate(r.createdAt)}</td>
      <td>${cpUserLabel(r.admin)}</td>
      <td>${escapeHtml(AUDIT_ACTION_LABELS[r.action] || r.action)}</td>
      <td>${r.targetUser ? cpUserLabel(r.targetUser) : `<span class="cell-muted">${escapeHtml(r.targetType || "")} ${escapeHtml(r.targetId ?? "")}</span>`}</td>
      <td>${cpAuditJson(r.before)}</td>
      <td>${cpAuditJson(r.after)}</td>
      <td class="cell-muted">${escapeHtml(r.ip || "")}</td>
    </tr>`).join("");
  const body = document.querySelector("#cpAuditTable tbody");
  if (more) body.insertAdjacentHTML("beforeend", html);
  else body.innerHTML = html || `<tr><td colspan="7" class="cell-muted">لا توجد عمليات</td></tr>`;
  if (rows.length) cpAuditLastId = rows[rows.length - 1].id;
  document.getElementById("cpAuditMore").style.display = rows.length === 50 ? "" : "none";
}

Object.assign(window, {
  loadCpPanel, cpSyncPolicyFee, saveCpPolicy,
  cpSyncGrantFee, grantCpPermission, revokeCpPermission,
  loadCpUser, cpAdminUnlock, cpAdminLock, cpSetFeatured, cpClearFeatured,
  saveCpPair, deleteCpPair, loadCpAudit,
});

// ============================================================
// الخلفيات (profile backgrounds) panel — /admin-dashboard/backgrounds/*
// Item ids are strings, so row buttons use data-* + delegation, not inline args.
// ============================================================
let bgCatalogue = [];           // last GET /backgrounds, for the grant dropdown and confirms
let bgCurrentUserId = null;     // row id of the user shown in "خلفيات مستخدم"

const bgIsVideo = (url) => /\.(mp4|webm)(\?|$)/i.test(String(url || ""));

function bgThumb(item) {
  const preview = normalizeGiftImageUrl(item.previewUrl);
  const asset = normalizeGiftImageUrl(item.assetUrl);
  const style = "width:54px;height:72px;object-fit:cover;border-radius:6px;background:#0002";
  if (preview) return `<img src="${escapeHtml(preview)}" alt="" style="${style}" />`;
  if (asset && bgIsVideo(asset)) return `<video src="${escapeHtml(asset)}" muted preload="metadata" style="${style}"></video>`;
  if (asset) return `<img src="${escapeHtml(asset)}" alt="" style="${style}" />`;
  return "";
}

function bgSyncFree() {
  const price = document.getElementById("bgPrice");
  price.disabled = document.getElementById("bgFree").checked;
  if (price.disabled) price.value = "";
}

async function loadBackgrounds() {
  bgCatalogue = (await apiFetch("/admin-dashboard/backgrounds"))?.data ?? [];
  document.querySelector("#bgTable tbody").innerHTML = bgCatalogue.length
    ? bgCatalogue.map((b) => {
      const k = escapeHtml(String(b.id));
      return `
      <tr>
        <td>${bgThumb(b)}</td>
        <td><input data-bg="${k}" data-f="name" class="form-input form-input--sm" style="width:150px" value="${escapeHtml(b.name || "")}" /></td>
        <td><input data-bg="${k}" data-f="isFree" type="checkbox" ${b.isFree ? "checked" : ""} /></td>
        <td><input data-bg="${k}" data-f="priceCoins" type="number" min="0" class="form-input form-input--sm" style="width:100px" value="${Number(b.priceCoins) || 0}" /></td>
        <td><input data-bg="${k}" data-f="isPurchasable" type="checkbox" ${b.isPurchasable ? "checked" : ""} /></td>
        <td><input data-bg="${k}" data-f="durationDays" type="number" min="1" class="form-input form-input--sm" style="width:90px" placeholder="أبدي" value="${b.durationDays == null ? "" : Number(b.durationDays)}" /></td>
        <td>${num(b.ownerCount)}</td>
        <td class="td-actions">
          <button class="btn btn-sm btn-primary" data-bg-action="save" data-bg-id="${k}">حفظ</button>
          <button class="btn btn-sm btn-bad" data-bg-action="delete" data-bg-id="${k}">حذف</button>
        </td>
      </tr>`;
    }).join("")
    : `<tr><td colspan="8" class="cell-muted">لا توجد خلفيات</td></tr>`;

  const sel = document.getElementById("bgGrantItem");
  const keep = sel.value;
  sel.innerHTML = `<option value="">— اختر خلفية —</option>` + bgCatalogue
    .map((b) => `<option value="${escapeHtml(String(b.id))}">${escapeHtml(b.name || "")} — ${b.isFree ? "مجانية" : `${num(b.priceCoins)} كوينز`}${b.durationDays ? ` · ${num(b.durationDays)} يوم` : ""}</option>`)
    .join("");
  if (bgCatalogue.some((b) => String(b.id) === keep)) sel.value = keep;
}

async function addBackground() {
  const file = document.getElementById("bgFile").files[0];
  const name = cpVal("bgName");
  const isFree = document.getElementById("bgFree").checked;
  const price = Number(cpVal("bgPrice") || 0);
  const duration = cpVal("bgDuration");
  if (!file) return showToast("اختر ملف الخلفية");
  if (!name) return showToast("اكتب اسم الخلفية");
  if (!isFree && !(price > 0)) return showToast("حدد السعر أو علّم «مجانية»");
  if (duration !== "" && !(Number(duration) >= 1)) return showToast("المدة لازم تكون يوم أو أكتر، أو فاضية = أبدي");
  const fd = new FormData();
  fd.append("name", name);
  fd.append("is_free", isFree ? "true" : "false");
  fd.append("price_coins", isFree ? "0" : String(price));
  fd.append("duration_days", duration);
  fd.append("is_private", document.getElementById("bgPrivate").checked ? "true" : "false");
  fd.append("file", file);
  try {
    await apiFetch("/admin-dashboard/backgrounds", { method: "POST", body: fd });
    showToast("✓ تم رفع الخلفية");
    ["bgName", "bgPrice", "bgDuration"].forEach((id) => { document.getElementById(id).value = ""; });
    document.getElementById("bgFile").value = "";
    document.getElementById("bgFileLabel").textContent = "اختر ملف (صورة أو فيديو mp4/webm)";
    await loadBackgrounds();
  } catch (e) { showToast("خطأ: " + e.message); }
}

document.getElementById("bgTable")?.addEventListener("click", async (e) => {
  const btn = e.target?.closest?.("[data-bg-action]");
  if (!btn) return;
  const id = btn.getAttribute("data-bg-id");
  const bg = bgCatalogue.find((b) => String(b.id) === id);
  if (btn.getAttribute("data-bg-action") === "delete") {
    const owners = Number(bg?.ownerCount || 0);
    const msg = owners
      ? `«${bg?.name ?? ""}» هتتحذف نهائيًا، و${num(owners)} مستخدم بيملكها هيفقدها (ولو مركّبة على صفحته هتتشال). متأكد؟`
      : `«${bg?.name ?? ""}» هتتحذف نهائيًا. متأكد؟`;
    if (!(await cpConfirm("حذف خلفية", msg))) return;
    try {
      await apiFetch(`/admin-dashboard/backgrounds/${encodeURIComponent(id)}`, "DELETE");
      showToast("✓ تم حذف الخلفية");
      await loadBackgrounds();
      if (bgCurrentUserId) await loadUserBackgrounds(bgCurrentUserId);
    } catch (err) { showToast("خطأ: " + err.message); }
    return;
  }
  const field = (f) => [...document.querySelectorAll("#bgTable [data-bg]")]
    .find((el) => el.getAttribute("data-bg") === id && el.dataset.f === f);
  const isFree = Boolean(field("isFree")?.checked);
  const price = Number(field("priceCoins")?.value || 0);
  const duration = field("durationDays")?.value.trim() ?? "";
  if (!isFree && !(price > 0)) return showToast("حدد السعر أو علّم «مجانية»");
  if (duration !== "" && !(Number(duration) >= 1)) return showToast("المدة لازم تكون يوم أو أكتر، أو فاضية = أبدي");
  try {
    await apiFetch(`/admin-dashboard/backgrounds/${encodeURIComponent(id)}`, "PATCH", {
      name: field("name")?.value.trim() || undefined,
      isFree,
      priceCoins: isFree ? 0 : price,
      isPurchasable: Boolean(field("isPurchasable")?.checked),
      durationDays: duration === "" ? null : Number(duration),
    });
    showToast("✓ تم حفظ الخلفية");
    await loadBackgrounds();
  } catch (err) { showToast("خطأ: " + err.message); }
});

async function grantBackgroundToUser() {
  const itemId = document.getElementById("bgGrantItem").value;
  const displayId = cpVal("bgGrantUser");
  if (!itemId) return showToast("اختر خلفية");
  if (!displayId) return showToast("اكتب رقم المستخدم");
  try {
    const d = (await apiFetch(`/admin-dashboard/backgrounds/${encodeURIComponent(itemId)}/grant`, "POST", { displayId }))?.data;
    const exp = d?.userItem?.expiresAt ? ` — تنتهي ${fmtDate(d.userItem.expiresAt).slice(0, 10)}` : "";
    showToast(`✓ تم منح الخلفية لـ ${d?.user?.name ?? displayId}${exp}`);
    await loadBackgrounds();
    if (d?.user?.id && d.user.id === bgCurrentUserId) await loadUserBackgrounds(bgCurrentUserId);
  } catch (e) { showToast("خطأ: " + e.message); }
}

async function bgRevoke(itemId, body, label) {
  if (!(await cpConfirm("سحب خلفية", `هتتسحب «${label}» من المستخدم ده بس، ولو مركّبة على صفحته هتتشال. متأكد؟`))) return false;
  try {
    const d = (await apiFetch(`/admin-dashboard/backgrounds/${encodeURIComponent(itemId)}/revoke`, "POST", body))?.data;
    showToast(`✓ تم سحب الخلفية من ${d?.user?.name ?? ""}`);
    document.getElementById("bgRevokeReason").value = "";
    await loadBackgrounds();
    if (bgCurrentUserId && (d?.user?.id === bgCurrentUserId)) await loadUserBackgrounds(bgCurrentUserId);
    return true;
  } catch (e) { showToast("خطأ: " + e.message); return false; }
}

async function revokeBackgroundFromUser() {
  const itemId = document.getElementById("bgGrantItem").value;
  const displayId = cpVal("bgGrantUser");
  if (!itemId) return showToast("اختر خلفية");
  if (!displayId) return showToast("اكتب رقم المستخدم");
  const bg = bgCatalogue.find((b) => String(b.id) === itemId);
  await bgRevoke(itemId, { displayId, reason: cpVal("bgRevokeReason") || undefined }, bg?.name ?? "");
}

// `rowId` when refreshing from code (internal id); otherwise the typed Display ID.
async function loadUserBackgrounds(rowId) {
  const byRow = Number.isFinite(rowId) && rowId > 0;
  const q = byRow ? String(rowId) : cpVal("bgUserQuery");
  if (!q) return showToast("اكتب رقم المستخدم");
  const clear = () => { bgCurrentUserId = null; document.getElementById("bgUserBox").style.display = "none"; };
  let d;
  try {
    d = (await apiFetch(`/admin-dashboard/backgrounds/users/${encodeURIComponent(q)}${byRow ? "?by=id" : ""}`))?.data;
  } catch (e) { clear(); return showToast("خطأ: " + e.message); }
  if (!d?.user) { clear(); return showToast("المستخدم غير موجود"); }
  bgCurrentUserId = d.user.id;
  document.getElementById("bgUserQuery").value = d.user.displayId ?? d.user.id;
  document.getElementById("bgUserBox").style.display = "";
  const rows = d.backgrounds || [];
  document.getElementById("bgUserMeta").innerHTML = `${cpUserLabel(d.user)} — ${num(rows.length)} خلفية`;
  const now = Date.now();
  document.querySelector("#bgUserTable tbody").innerHTML = rows.length
    ? rows.map((r) => {
      const expired = r.expiresAt && new Date(r.expiresAt).getTime() < now;
      const status = [
        r.equipped ? '<span class="badge badge-approved">مركّبة</span>' : "",
        expired ? '<span class="badge badge-rejected">منتهية</span>' : "",
      ].join(" ") || '<span class="cell-muted">—</span>';
      return `
      <tr>
        <td>${bgThumb(r.item)}</td>
        <td>${escapeHtml(r.item?.name || "")}</td>
        <td>${fmtDate(r.acquiredAt)}</td>
        <td>${r.expiresAt ? fmtDate(r.expiresAt) : "أبدي"}</td>
        <td>${status}</td>
        <td><button class="btn btn-sm btn-bad" data-bg-revoke="${escapeHtml(String(r.item?.id ?? ""))}">سحب</button></td>
      </tr>`;
    }).join("")
    : `<tr><td colspan="6" class="cell-muted">المستخدم ده مش بيملك أي خلفية</td></tr>`;
}

document.getElementById("bgUserTable")?.addEventListener("click", async (e) => {
  const itemId = e.target?.closest?.("[data-bg-revoke]")?.getAttribute("data-bg-revoke");
  if (!itemId || !bgCurrentUserId) return;
  const bg = bgCatalogue.find((b) => String(b.id) === itemId);
  await bgRevoke(itemId, { userId: bgCurrentUserId, reason: cpVal("bgRevokeReason") || undefined }, bg?.name ?? "");
});

// The audit log lives in the CP tab; open it filtered to background actions.
// The filter is set before navigate() so the tab's own load already asks for BG.
function openBgAudit() {
  document.getElementById("cpAuditAction").value = "BG";
  document.getElementById("cpAuditUser").value = "";
  navigate("cp");
  setTimeout(() => document.getElementById("cpAuditTable")?.closest(".form-card")?.scrollIntoView({ block: "start" }), 300);
}

Object.assign(window, {
  loadBackgrounds, bgSyncFree, addBackground,
  grantBackgroundToUser, revokeBackgroundFromUser, loadUserBackgrounds, openBgAudit,
});


// ============================================================
// سجل تعديلات التارجت — who moved whose target, by how much, and when.
// ============================================================
const TL_KIND_AR = {
  admin_deduct: "خصم من الإدارة",
  admin_add: "إضافة من الإدارة",
  sale_out: "بيع تارجت",
  sale_in: "شراء تارجت",
  convert: "تبديل لكوينزات",
  charge: "شحن (تارجت الوكيل)",
  charge_reversal: "إلغاء تارجت الشحن",
};

function tlWho(p) {
  if (!p) return "—";
  const id = p.displayId ?? p.id;
  return `${escapeHtml(p.name || "")}${p.isAdmin ? " (مشرف)" : ""}<div class="cell-muted">ID ${escapeHtml(String(id ?? ""))}</div>`;
}

async function tlLoad(page) {
  const q = new URLSearchParams({ page: String(page || 1) });
  const term = document.getElementById("tl_q").value.trim();
  const kind = document.getElementById("tl_kind").value;
  if (term) q.set("q", term);
  if (kind) q.set("kind", kind);
  const res = await apiFetch("/admin-dashboard/target-movements?" + q.toString());
  const d = res?.data || { rows: [], total: 0, page: 1, perPage: 50, totals: [] };
  const amt = (v) => {
    const n = Number(v);
    const txt = Math.abs(n).toLocaleString("en-US");
    return n < 0
      ? `<strong style="color:#e5484d">−${txt}</strong>`
      : `<strong style="color:#46a758">+${txt}</strong>`;
  };
  document.querySelector("#tlTable tbody").innerHTML = d.rows.length
    ? d.rows.map((r) => `
      <tr>
        <td>${escapeHtml(new Date(r.createdAt).toLocaleString("ar-EG"))}</td>
        <td>${tlWho(r.user)}</td>
        <td>${escapeHtml(r.agency?.agencyName || "#" + r.agency?.id)}<div class="cell-muted">${r.agency?.type === "HOSTING" ? "وكالة مضيفين" : r.agency?.type === "CHARGING" ? "وكالة شحن" : ""}</div></td>
        <td>${escapeHtml(TL_KIND_AR[r.kind] || r.kind)}</td>
        <td>${amt(r.amountCoins)}</td>
        <td>${tlWho(r.actor)}</td>
        <td>${tlWho(r.counterpart)}</td>
        <td class="cell-muted">${escapeHtml(r.note || "")}</td>
      </tr>`).join("")
    : `<tr><td colspan="8" class="cell-muted">لا توجد حركات</td></tr>`;
  document.getElementById("tlTotals").innerHTML = (d.totals || [])
    .map((t) => `${escapeHtml(TL_KIND_AR[t.kind] || t.kind)}: ${t.count} مرة · ${amt(t.amountCoins)}`)
    .join(" &nbsp;|&nbsp; ");
  const pages = Math.max(1, Math.ceil(d.total / d.perPage));
  document.getElementById("tlMeta").innerHTML =
    `${Number(d.total).toLocaleString("en-US")} حركة · صفحة ${d.page} من ${pages} ` +
    (d.page > 1 ? `<button class="btn btn-outline btn-sm" onclick="tlLoad(${d.page - 1})">السابق</button>` : "") +
    (d.page < pages ? `<button class="btn btn-outline btn-sm" onclick="tlLoad(${d.page + 1})">التالي</button>` : "");
}

// Held products include badges, frames, entrances and profile decoration.
window.openHeldItems = async function(publicId) {
  try {
    const data = (await apiFetch(`/admin-products/holdings/${publicId}`)).data;
    let box = document.getElementById('heldItemsModal');
    if (!box) {
      box = document.createElement('dialog'); box.id = 'heldItemsModal';
      box.style.cssText = 'max-width:720px;width:90%;background:#172033;color:white;border:1px solid #666;border-radius:12px;padding:24px';
      document.body.appendChild(box);
    }
    box.replaceChildren();
    const heading = document.createElement('h3');
    heading.textContent = `${data.user.name} #${data.user.displayId ?? data.user.id} — الممتلكات`;
    box.appendChild(heading);
    if (!data.items.length) box.appendChild(document.createTextNode('لا توجد ممتلكات حالياً'));
    for (const row of data.items) {
      const line = document.createElement('p');
      line.textContent = `${row.item.name} (${row.item.type}) `;
      const button = document.createElement('button'); button.className = 'btn-bad'; button.textContent = 'سحب';
      button.onclick = async () => {
        if (!confirm('سحب هذا المنتج من المستخدم؟')) return;
        button.disabled = true;
        try { await apiFetch('/admin-products/revoke', 'POST', { publicId, itemId: row.itemId }); await openHeldItems(publicId); }
        catch (e) { showToast(e.message); button.disabled = false; }
      };
      line.appendChild(button); box.appendChild(line);
    }
    const close = document.createElement('button'); close.textContent = 'إغلاق'; close.onclick = () => box.close(); box.appendChild(close);
    if (!box.open) box.showModal();
  } catch (e) { showToast(e.message); }
};
window.revokeAllGrants = async function(itemId) {
  if (!confirm('سحب هذا المنتج من كل من حصل عليه بمنحة؟ (المشتريات والهدايا لا تتأثر)')) return;
  try {
    const result = await apiFetch('/admin-products/revoke', 'POST', { itemId, scope: 'all' });
    showToast(`تم السحب من ${result.data.count} مستخدم`); await loadProducts();
  } catch (e) { showToast(e.message); }
};
