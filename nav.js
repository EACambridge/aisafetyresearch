// Top bar: when someone is signed in, swap "Sign up" for "Your account" and add "Share your research".
// Reads the sign-in Supabase keeps in this browser, so pages don't need to load the database library.
(function () {
  var signedIn = false;
  try {
    for (var i = 0; i < localStorage.length; i++) {
      var k = localStorage.key(i);
      if (/^sb-.+-auth-token$/.test(k) && localStorage.getItem(k)) { signedIn = true; break; }
    }
  } catch (e) {}
  var links = document.querySelector(".streak-nav .links");
  if (!links || !signedIn) return;
  var here = location.pathname.split("/").pop() || "index.html";
  var signup = links.querySelector('a[href="login.html"]');
  if (signup) {
    signup.textContent = "Your account";
    signup.href = "account.html";
    if (here === "account.html") signup.setAttribute("aria-current", "page"); else signup.removeAttribute("aria-current");
  }
  if (!links.querySelector('a[href="share.html"]')) {
    var a = document.createElement("a");
    a.href = "share.html"; a.textContent = "Share your research";
    links.insertBefore(a, signup || null);
  }
})();
