# Offline, from the repository root (Falco 1.21):
# main=$(mktemp); printf 'table forem_agent_routing { "__public_markdown__": "1" }\ninclude "agent_page_routing.vcl";\n' > "$main"
# falco test -I spec/fastly -I config/fastly/snippets "$main"
# rm "$main"

// @scope: recv
sub test_browser_navigation_uses_one_variant_without_rewriting_accept {
  set req.url = "/some-author/a-story";
  set req.http.Accept = "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8";
  testing.call_subroutine("vcl_recv");
  assert.equal(req.http.X-Forem-Browser-HTML, "1");
  assert.equal(req.http.Accept, "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8");
  assert.is_notset(req.http.X-Forem-Agent-Variant);

  set req.http.Accept = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8";
  testing.call_subroutine("vcl_recv");
  assert.equal(req.http.X-Forem-Browser-HTML, "1");

  set req.http.Accept = "*/*";
  testing.call_subroutine("vcl_recv");
  assert.equal(req.http.X-Forem-Browser-HTML, "1");
}

// @scope: recv
sub test_format_negotiation_cannot_use_the_browser_variant {
  set req.url = "/";
  set req.http.X-Forem-Browser-HTML = "1";
  set req.http.Accept = "application/json";
  testing.call_subroutine("vcl_recv");
  assert.is_notset(req.http.X-Forem-Browser-HTML);

  set req.http.Accept = "text/html;q=0.2, application/json";
  testing.call_subroutine("vcl_recv");
  assert.is_notset(req.http.X-Forem-Browser-HTML);

  set req.http.Accept = "text/html, text/markdown;q=0, */*;q=0.8";
  testing.call_subroutine("vcl_recv");
  assert.is_notset(req.http.X-Forem-Browser-HTML);
  assert.equal(req.http.X-Forem-Agent-Variant, "public:reader");

  set req.url = "/index.md";
  set req.http.Accept = "text/html";
  testing.call_subroutine("vcl_recv");
  assert.is_notset(req.http.X-Forem-Browser-HTML);
  assert.equal(req.http.X-Forem-Agent-Variant, "public:reader");
}

// @scope: recv
sub test_xhr_and_non_page_paths_keep_their_negotiation {
  set req.http.Accept = "*/*";
  set req.http.X-Requested-With = "XMLHttpRequest";
  testing.call_subroutine("vcl_recv");
  assert.is_notset(req.http.X-Forem-Browser-HTML);

  unset req.http.X-Requested-With;
  set req.url = "/api/articles";
  set req.http.X-Forem-Browser-HTML = "1";
  testing.call_subroutine("vcl_recv");
  assert.is_notset(req.http.X-Forem-Browser-HTML);
}

// @scope: fetch
sub test_only_marked_browser_html_replaces_the_exact_accept_token {
  set beresp.http.Vary = "X-Req-Host, aCcEpT, Accept-Encoding,X-Loggedin";
  set req.http.X-Forem-Browser-HTML = "1";
  testing.call_subroutine("vcl_fetch");
  assert.equal(beresp.http.Vary, "X-Req-Host, aCcEpT, Accept-Encoding,X-Loggedin");

  set beresp.http.X-Forem-Public-Markdown = "1";
  testing.call_subroutine("vcl_fetch");
  assert.equal(beresp.http.Vary, "X-Req-Host, X-Forem-Browser-HTML, Accept-Encoding,X-Loggedin");
  assert.equal(beresp.http.X-Forem-Public-Markdown, "1");

  # Edge fetch of the shield's already-transformed object.
  testing.call_subroutine("vcl_fetch");
  assert.equal(beresp.http.Vary, "X-Req-Host, X-Forem-Browser-HTML, Accept-Encoding,X-Loggedin");

  unset req.http.X-Forem-Browser-HTML;
  set beresp.http.Vary = "Accept,Accept-Encoding";
  testing.call_subroutine("vcl_fetch");
  assert.equal(beresp.http.Vary, "Accept,Accept-Encoding");
}

// @scope: fetch
sub test_declined_reader_candidate_cannot_be_cached {
  set req.http.X-Forem-Agent-Variant = "public:reader";
  set beresp.http.Vary = "Accept";
  set beresp.http.X-Forem-Public-Markdown = "1";
  testing.call_subroutine("vcl_fetch");
  assert.false(beresp.cacheable);
  assert.equal(beresp.http.Surrogate-Control, "no-store");
  assert.equal(beresp.http.Vary, "Accept, X-Forem-Agent-Variant");
}

// @scope: deliver
sub test_final_delivery_restores_client_vary {
  set resp.http.X-Forem-Public-Markdown = "1";
  set resp.http.Vary = "X-Forem-Browser-HTML, Accept-Encoding, X-Req-Host, X-Loggedin";
  testing.call_subroutine("vcl_deliver");
  assert.is_notset(resp.http.X-Forem-Public-Markdown);
  assert.equal(resp.http.Vary, "Accept, Accept-Encoding, X-Req-Host, X-Loggedin");
}
