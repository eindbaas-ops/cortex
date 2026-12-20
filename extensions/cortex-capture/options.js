const input = document.getElementById("base");
chrome.storage.sync.get("composerBase").then(({ composerBase }) => (input.value = composerBase || ""));
input.addEventListener("change", async () => {
  const v = input.value.trim();
  if (v && !/^http:\/\/(127\.0\.0\.1|localhost|\[::1\]):\d+\/?$/.test(v)) {
    document.getElementById("saved").textContent = "Use a local address such as http://127.0.0.1:4310: Composer runs on this Mac.";
    return;
  }
  await chrome.storage.sync.set({ composerBase: v });
  document.getElementById("saved").textContent = "Saved.";
});
