(function () {
  "use strict";
  const $ = id => document.getElementById(id);
  const match = /^\/p\/([0-9a-f]{32})\/?$/.exec(location.pathname);
  const hosted = ["catsdogs-example.web.app", "catsdogs-example.firebaseapp.com"].includes(location.hostname);
  const database = "https://catsdogs-example-default-rtdb.firebaseio.com/live/shared/";
  const canonical = match && location.origin + "/p/" + match[1];

  function unavailable(retry) {
    $("pending").hidden = false;
    $("status").textContent = retry ? "网络暂时不可用，请重试。" : "这条贴文不存在或已停止公开分享。";
    $("retry").hidden = !retry;
  }

  // Untrusted content is never interpreted as markup, links never carry the share token as a referrer.
  function prose(id, value) {
    if (typeof value !== "string" || !value) return;
    const node = $(id);
    node.hidden = false;
    const re = /(?:^|[^a-z0-9_@./:+-])((?:https?:\/\/)?(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:xn--[a-z0-9-]{2,59}|[a-z]{2,63})(?![a-z0-9_@-])(?::[0-9]{1,5})?(?![:@0-9])(?:[/?#][^\s<>"“”‘’、，。！？；：（）《》【】\x00-\x1F\\]*)?)/gi;
    let m, last = 0;
    while ((m = re.exec(value))) {
      const index = re.lastIndex - m[1].length;
      const text = m[1].replace(/[.,;:!?'…*]+$/, "").replace(/\)$/, ch => m[1].includes("(") ? ch : "");
      let url;
      try { url = new URL(/^https?:\/\//i.test(text) ? text : "https://" + text); }
      catch (_) { continue; }
      if (url.username || url.password || /\.(localhost|local|internal|localdomain)$/i.test(url.hostname) ||
          /[\u200b-\u200f\u202a-\u202e\u2066-\u2069]/.test(text)) continue;
      const a = document.createElement("a");
      a.textContent = text;
      a.href = url.href;
      a.rel = "noreferrer noopener nofollow ugc";
      node.append(value.slice(last, index), a);
      last = index + text.length;
    }
    node.append(value.slice(last));
  }

  function render(post) {
    if (!post || !/^[1-9][0-9]{0,18}$/.test(String(post.post)) ||
        typeof post.name !== "string" || !post.name || typeof post.text !== "string" ||
        !Number.isFinite(post.created) || !Number.isFinite(new Date(post.created).getTime())) return unavailable(false);
    document.title = (post.title || post.name + " 的贴文") + " · cats&dogs";
    // Clients that render JS can use the actual headline. Do not put any
    // share identifier in static metadata or an image URL.
    const description = (post.lead || post.text || post.note || post.name + " 分享的贴文").slice(0, 160);
    for (const tag of document.querySelectorAll('meta[property="og:title"],meta[name="twitter:title"]')) tag.content = document.title;
    for (const tag of document.querySelectorAll('meta[property="og:description"],meta[name="twitter:description"]')) tag.content = description;
    $("initial").textContent = Array.from(post.name)[0];
    $("name").textContent = post.name;
    const date = new Date(post.created);
    $("time").dateTime = date.toISOString();
    $("time").textContent = date.toLocaleString(undefined, {
      year:"numeric", month:"2-digit", day:"2-digit", hour:"2-digit", minute:"2-digit"
    });
    if (typeof post.by === "string" && post.by) {
      $("repost").hidden = false;
      $("by").textContent = post.by;
      prose("note", post.note);
    }
    for (const key of ["title", "lead"]) prose(key, post[key]);
    prose("body", post.text);
    if (typeof post.cover === "string" && post.cover.length <= 174764 &&
        /^\/9j\/[A-Za-z0-9+/]+={0,2}$/.test(post.cover)) {
      const img = $("cover");
      img.onload = () => { img.hidden = false; };
      img.src = "data:image/jpeg;base64," + post.cover;
    }
    if (!post.text && !post.cover && !post.lead) $("body").textContent = "请在 cats&dogs 中查看这条贴文的媒体。";
    $("open").href = "catsdogs://post/" + post.post;
    $("share").hidden = typeof navigator.share !== "function";
    $("pending").hidden = true;
    $("post").hidden = false;
  }
  async function load() {
    if (location.pathname === "/") {
      $("status").textContent = "请打开收到的 cats&dogs 分享链接查看贴文。";
      return;
    }
    if (!match) return unavailable(false);
    const url = hosted ? database + match[1] + ".json" : canonical + ".json";
    $("retry").hidden = true;
    $("status").textContent = "正在读取贴文…";
    const abort = typeof AbortController === "function" ? new AbortController() : null;
    let timer;
    try {
      const timeout = new Promise((_, reject) => {
        timer = setTimeout(() => {
          if (abort) abort.abort();
          reject(new Error("timeout"));
        }, 15000);
      });
      const response = await Promise.race([timeout, fetch(url, {
        signal: abort ? abort.signal : undefined, credentials:"omit", cache:"no-store", referrerPolicy:"no-referrer"
      })]);
      if (!response.ok) return unavailable(response.status >= 500 || response.status === 429);
      render(await Promise.race([timeout, response.json()]));
    } catch (_) { unavailable(true); }
    finally { clearTimeout(timer); }
  }
  $("retry").onclick = load;
  $("share").onclick = async () => {
    if (!canonical || $("post").hidden) return;
    try {
      await navigator.share({url:canonical});
    } catch (error) {
      if (!error || error.name !== "AbortError") $("result").textContent = "请复制链接后分享。";
    }
  };
  $("copy").onclick = async () => {
    try {
      await navigator.clipboard.writeText(canonical);
      $("result").textContent = "链接已复制";
    } catch (_) {
      const field = $("fallback");
      field.hidden = false;
      field.value = canonical;
      field.focus();
      field.select();
      $("result").textContent = "请复制选中的链接";
    }
  };
  load();
})();
