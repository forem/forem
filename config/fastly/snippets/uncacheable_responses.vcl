sub vcl_fetch {
  # Fastly's default VCL passes on `Cache-Control: private` (creating a
  # hit-for-pass marker so concurrent requests do not queue), but ignores a
  # bare `Cache-Control: no-store` or `Surrogate-Control: no-store` and applies
  # the service Default TTL. Leave `private` responses to Fastly's hit-for-pass
  # handling, and never store responses that omit `private` yet specify
  # `no-store`.
  if ((!beresp.http.Cache-Control || beresp.http.Cache-Control !~ "(?i)private") && (beresp.http.Cache-Control ~ "(?i)no-store" || beresp.http.Surrogate-Control ~ "(?i)no-store")) {
    set beresp.ttl = 0s;
    set beresp.grace = 0s;
    set beresp.stale_while_revalidate = 0s;
    set beresp.cacheable = false;
    set beresp.http.Surrogate-Control = "no-store";
  }
}
