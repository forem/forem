import { truncateStr } from './base.js';

const REDACTED_LABEL = '[REDACTED]';

// All 81 patterns ported from Ruby's SensitiveDataScrubber
const PATTERNS = [
  // === Cloud provider keys ===
  { name: 'AWS Access Key',
    regex: /(?<![A-Z0-9])(A3T[A-Z0-9]|AKIA|AGPA|AROA|AIPA|ANPA|ANVA|ASIA)[A-Z0-9]{16}(?![A-Z0-9])/g },
  { name: 'AWS Secret Key',
    regex: /(?<=[\s:='"])[A-Za-z0-9/+=]{40}(?=[\s'"&])/g,
    context: /aws[_\s]?secret/i },
  { name: 'AWS MWS Key',
    regex: /amzn\.mws\.[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g },
  { name: 'AWS AppSync Key',
    regex: /da2-[a-z0-9]{26}/g },
  { name: 'Google API Key',
    regex: /AIza[0-9A-Za-z\-_]{35}/g },
  { name: 'Google OAuth Token',
    regex: /ya29\.[0-9A-Za-z\-_]+/g },
  { name: 'GCP Service Account',
    regex: /"type"\s*:\s*"service_account"/g },

  // === Code hosting & CI/CD ===
  { name: 'GitHub Token',
    regex: /(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_]{36,}/g },
  { name: 'GitHub Fine-Grained Token',
    regex: /github_pat_[A-Za-z0-9]{22}_[A-Za-z0-9_]{59,}/g },
  { name: 'GitLab Token',
    regex: /glpat-[A-Za-z0-9\-_]{20,}/g },
  { name: 'Bitbucket Token',
    regex: /ATBB[A-Za-z0-9]{32,}/g },
  { name: 'CircleCI Token',
    regex: /circle-token\s*[=:]\s*[A-Za-z0-9]{40}/g },
  { name: 'Travis CI Token',
    regex: /travis-token\s*[=:]\s*[A-Za-z0-9]{22}/g },
  { name: 'Heroku API Key',
    regex: /(?:heroku[_\s-]*(?:api[_\s-]*)?key|heroku[_\s-]*token)\s*[=:]\s*["']?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}["']?/gi },
  { name: 'Vercel Token',
    regex: /vercel_[A-Za-z0-9]{24}/g },
  { name: 'Netlify Token',
    regex: /netlify_[A-Za-z0-9]{40,}/g },

  // === Payment & SaaS ===
  { name: 'Stripe Secret Key',
    regex: /[sr]k_live_[A-Za-z0-9]{20,}/g },
  { name: 'Stripe Publishable Key',
    regex: /pk_live_[A-Za-z0-9]{20,}/g },
  { name: 'Stripe Restricted Key',
    regex: /rk_live_[A-Za-z0-9]{20,}/g },
  { name: 'PayPal Token',
    regex: /access_token\$production\$[A-Za-z0-9]{16}\$[A-Za-z0-9]{32}/g },
  { name: 'Square Access Token',
    regex: /sq0atp-[A-Za-z0-9\-_]{22}/g },
  { name: 'Square OAuth Secret',
    regex: /sq0csp-[A-Za-z0-9\-_]{43}/g },

  // === Communication ===
  { name: 'Slack Token',
    regex: /xox[bpas]-[0-9]{10,}-[A-Za-z0-9\-]+/g },
  { name: 'Slack Webhook',
    regex: /https:\/\/hooks\.slack\.com\/services\/T[A-Z0-9]+\/B[A-Z0-9]+\/[A-Za-z0-9]+/g },
  { name: 'Discord Token',
    regex: /[MN][A-Za-z\d]{23,}\.[\w-]{6}\.[\w-]{27,}/g,
    discordToken: true },
  { name: 'Twilio API Key',
    regex: /SK[a-f0-9]{32}/g },
  { name: 'SendGrid API Key',
    regex: /SG\.[A-Za-z0-9\-_]{22}\.[A-Za-z0-9\-_]{43}/g },
  { name: 'Mailgun API Key',
    regex: /key-[A-Za-z0-9]{32}/g,
    context: /mailgun/i },

  // === AI/ML ===
  { name: 'OpenAI API Key',
    regex: /sk-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}/g },
  { name: 'OpenAI Project Key',
    regex: /sk-proj-[A-Za-z0-9\-_]{40,}/g },
  { name: 'Anthropic API Key',
    regex: /sk-ant-[A-Za-z0-9\-_]{40,}/g },
  { name: 'HuggingFace Token',
    regex: /hf_[A-Za-z0-9]{34}/g },

  // === Database & infrastructure ===
  { name: 'Database URL',
    regex: /(postgres|mysql|mongodb|redis|amqp):\/\/[^ \t\n\r\f\v"'`<>]+@[^ \t\n\r\f\v"'`<>]+/g,
    databaseUrl: true },
  { name: 'JDBC Connection',
    regex: /jdbc:[a-z]+:\/\/[^ \t\n\r\f\v"'`<>]+/g },
  { name: 'Firebase URL',
    regex: /https:\/\/[a-z0-9-]+\.firebaseio\.com/g },
  { name: 'Firebase Key',
    regex: /AAAA[A-Za-z0-9_-]{7}:[A-Za-z0-9_-]{140}/g },

  // === Private keys ===
  { name: 'RSA Private Key',
    regex: /-----BEGIN RSA PRIVATE KEY-----/g },
  { name: 'DSA Private Key',
    regex: /-----BEGIN DSA PRIVATE KEY-----/g },
  { name: 'EC Private Key',
    regex: /-----BEGIN EC PRIVATE KEY-----/g },
  { name: 'OpenSSH Private Key',
    regex: /-----BEGIN OPENSSH PRIVATE KEY-----/g },
  { name: 'PGP Private Key',
    regex: /-----BEGIN PGP PRIVATE KEY BLOCK-----/g },
  { name: 'Generic Private Key',
    regex: /-----BEGIN PRIVATE KEY-----/g },

  // === Generic secret patterns ===
  { name: 'Bearer Token',
    regex: /Bearer\s+[A-Za-z0-9\-_.]{20,}/g },
  { name: 'Basic Auth Header',
    regex: /Basic\s+[A-Za-z0-9+/=]{20,}/g },
  { name: 'JWT Token',
    regex: /eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/g,
    jwtToken: true },
  { name: 'Hex Secret (32+)',
    regex: /(?:secret|token|key|password|passwd|pwd|api_key|apikey|auth)\s*[=:]\s*["']?[A-Fa-f0-9]{32,}["']?/gi },
  { name: 'Base64 Secret',
    regex: /(?:secret|token|key|password|passwd|pwd|api_key|apikey|auth)\s*[=:]\s*["']?[A-Za-z0-9+/]{40,}={0,2}["']?/gi },

  // === PII & paths ===
  { name: 'Home Directory',
    regex: /(?:\/Users\/|\/home\/|C:\\Users\\)[A-Za-z0-9._-]+/gi },
  { name: 'Email Address',
    regex: /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Z]{2,}\b/gi },
  { name: 'IPv4 Address',
    regex: /\b(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\b/g },
  { name: 'SSH Connection',
    regex: /ssh\s+[A-Za-z0-9._-]+@[A-Za-z0-9._-]+/g },
];

const SKIP_IN_TOOL_OUTPUT = new Set(['Home Directory', 'IPv4 Address', 'Email Address']);

// Linear-time Discord token matcher. The regex form backtracks
// quadratically on long word runs (e.g. repeated 'M') because every
// candidate start rescans the run. This scanner preserves the regex
// semantics ([MN] + >=23 alnum + '.' + exactly 6 word chars + '.' +
// >=27 word chars) in one pass: a failed candidate skips to the end
// of its first-segment run, since every later start in that run ends
// at the same dot positions.
function replaceDiscordTokens(text, onMatch) {
  if (text.length < 59 || text.indexOf('.') === -1) return text;
  const isAlnumCode = (c) => (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
  const isWordCode = (c) => isAlnumCode(c) || c === 95 || c === 45;
  let result = '';
  let lastCopied = 0;
  let i = 0;
  while (i < text.length) {
    if (text[i] !== 'M' && text[i] !== 'N') {
      i += 1;
      continue;
    }
    let j = i + 1;
    while (j < text.length && isAlnumCode(text.charCodeAt(j))) j += 1;
    let matchedEnd = 0;
    if (j - i >= 24 && text[j] === '.') {
      let k = j + 1;
      while (k < text.length && isWordCode(text.charCodeAt(k))) k += 1;
      if (k - (j + 1) === 6 && text[k] === '.') {
        let m = k + 1;
        while (m < text.length && isWordCode(text.charCodeAt(m))) m += 1;
        if (m - (k + 1) >= 27) matchedEnd = m;
      }
    }
    if (matchedEnd > 0) {
      onMatch();
      result += text.slice(lastCopied, i) + REDACTED_LABEL;
      lastCopied = matchedEnd;
      i = matchedEnd;
    } else {
      i = j > i ? j : i + 1;
    }
  }
  return lastCopied === 0 ? text : result + text.slice(lastCopied);
}

// Linear-time Database URL matcher preserving the regex semantics: within
// each maximal run of non-whitespace/non-quote/non-angle characters, the
// match (if any) starts at the earliest scheme whose end is before the
// run's last '@' (with at least one char around it) and extends to the run
// end. The regex form rescans to the run end from every scheme occurrence.
const DB_SCHEMES = ['postgres://', 'mysql://', 'mongodb://', 'redis://', 'amqp://'];
function replaceDatabaseUrls(text, onMatch) {
  if (text.length < 10 || text.indexOf('@') === -1 || text.indexOf('://') === -1) return text;
  const isRunCode = (c) =>
    c !== 32 && c !== 9 && c !== 10 && c !== 13 && c !== 12 && c !== 11 &&
    c !== 34 && c !== 39 && c !== 96 && c !== 60 && c !== 62;
  let result = '';
  let lastCopied = 0;
  let pos = 0;
  while (pos < text.length) {
    const sep = text.indexOf('://', pos);
    if (sep === -1) break;
    let schemeStart = -1;
    let schemeLen = 0;
    for (const scheme of DB_SCHEMES) {
      const cand = sep - (scheme.length - 3);
      if (cand >= lastCopied && text.startsWith(scheme, cand)) {
        schemeStart = cand;
        schemeLen = scheme.length;
        break;
      }
    }
    if (schemeStart === -1) {
      pos = sep + 3;
      continue;
    }
    const afterScheme = schemeStart + schemeLen;
    let runEnd = afterScheme;
    while (runEnd < text.length && isRunCode(text.charCodeAt(runEnd))) runEnd += 1;
    let hasAt = false;
    for (let k = afterScheme + 1; k < runEnd - 1; k += 1) {
      if (text.charCodeAt(k) === 64) {
        hasAt = true;
        break;
      }
    }
    if (hasAt) {
      onMatch();
      result += text.slice(lastCopied, schemeStart) + REDACTED_LABEL;
      lastCopied = runEnd;
    }
    pos = runEnd;
  }
  return lastCopied === 0 ? text : result + text.slice(lastCopied);
}

// Linear-time JWT matcher preserving the regex semantics. A failed
// candidate at an 'eyJ' start shares its first-segment dot and following
// segments with every later 'eyJ' start in the same word run, so the scan
// skips to that run's end instead of retrying at each occurrence.
function replaceJwtTokens(text, onMatch) {
  if (text.indexOf('eyJ') === -1) return text;
  const isWordCode = (c) =>
    (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95 || c === 45;
  let result = '';
  let lastCopied = 0;
  let i = 0;
  while (i < text.length) {
    const start = text.indexOf('eyJ', i);
    if (start === -1) break;
    let j = start;
    while (j < text.length && isWordCode(text.charCodeAt(j))) j += 1;
    let matchedEnd = 0;
    if (j - start >= 13 && text[j] === '.' && text.startsWith('eyJ', j + 1)) {
      let k = j + 1;
      while (k < text.length && isWordCode(text.charCodeAt(k))) k += 1;
      if (k - (j + 1) >= 13 && text[k] === '.') {
        let m = k + 1;
        while (m < text.length && isWordCode(text.charCodeAt(m))) m += 1;
        if (m - (k + 1) >= 10) matchedEnd = m;
      }
    }
    if (matchedEnd > 0) {
      onMatch();
      result += text.slice(lastCopied, start) + REDACTED_LABEL;
      lastCopied = matchedEnd;
      i = matchedEnd;
    } else {
      i = j > start ? j : start + 3;
    }
  }
  return lastCopied === 0 ? text : result + text.slice(lastCopied);
}

export function scrub(normalizedData) {
  const data = deepClone(normalizedData);
  const redactionCounts = {};

  const messages = data.messages || [];
  for (const msg of messages) {
    scrubMessage(msg, redactionCounts);
  }

  // Metadata can carry secrets too (e.g. working_directory from a session
  // file's cwd), so scrub it with the same patterns as message text.
  if (data.metadata) {
    data.metadata = scrubMetadata(data.metadata, redactionCounts);
  }

  const redactions = Object.entries(redactionCounts)
    .sort((a, b) => b[1] - a[1])
    .map(([name, count]) => ({ pattern_name: name, match_count: count }));

  return { scrubbed_data: data, redactions };
}

export function scrubText(text) {
  for (const pattern of PATTERNS) {
    if (pattern.context && !pattern.context.test(text)) continue;
    if (pattern.discordToken) {
      text = replaceDiscordTokens(text, () => {});
      continue;
    }
    if (pattern.databaseUrl) {
      text = replaceDatabaseUrls(text, () => {});
      continue;
    }
    if (pattern.jwtToken) {
      text = replaceJwtTokens(text, () => {});
      continue;
    }
    // Reset regex lastIndex for global patterns
    pattern.regex.lastIndex = 0;
    text = text.replace(pattern.regex, REDACTED_LABEL);
  }
  return text;
}

function scrubMessage(message, redactionCounts) {
  const content = message.content || [];
  const messageRedactionCounts = {};

  for (const block of content) {
    const isToolOutput = block.type === 'tool_call';

    if (block.text) {
      block.text = scrubTextField(block.text, false, redactionCounts, messageRedactionCounts);
    }
    if (block.input) {
      block.input = scrubTextField(String(block.input), isToolOutput, redactionCounts, messageRedactionCounts);
    }
    if (block._truncateAfterScrub) {
      delete block._truncateAfterScrub;
      if (typeof block.input === 'string' && block.input) {
        const capped = truncateStr(block.input, 200);
        // Truncation can expose a secret-shaped value that only matches
        // at the capped length; re-scrub the capped text (counts merge).
        block.input = capped === block.input
          ? capped
          : scrubTextField(capped, isToolOutput, redactionCounts, messageRedactionCounts);
      }
    }
    if (block.output) {
      block.output = scrubTextField(String(block.output), true, redactionCounts, messageRedactionCounts);
    }
  }

  const messageRedactions = Object.entries(messageRedactionCounts)
    .map(([name, count]) => ({ pattern_name: name, match_count: count }));
  if (messageRedactions.length > 0) {
    message.metadata = { ...(message.metadata || {}), redactions: messageRedactions };
  }
}

function scrubMetadata(value, redactionCounts) {
  if (typeof value === 'string') {
    return scrubTextField(value, false, redactionCounts);
  }
  if (Array.isArray(value)) {
    return value.map((item) => scrubMetadata(item, redactionCounts));
  }
  if (value && typeof value === 'object') {
    const scrubbed = {};
    for (const [key, item] of Object.entries(value)) {
      scrubbed[key] = scrubMetadata(item, redactionCounts);
    }
    return scrubbed;
  }
  return value;
}

function scrubTextField(text, isToolOutput, redactionCounts, messageRedactionCounts = {}) {
  for (const pattern of PATTERNS) {
    if (isToolOutput && SKIP_IN_TOOL_OUTPUT.has(pattern.name)) continue;
    if (pattern.context && !pattern.context.test(text)) continue;
    if (pattern.discordToken || pattern.databaseUrl || pattern.jwtToken) {
      const replace = pattern.discordToken
        ? replaceDiscordTokens
        : pattern.databaseUrl
          ? replaceDatabaseUrls
          : replaceJwtTokens;
      text = replace(text, () => {
        redactionCounts[pattern.name] = (redactionCounts[pattern.name] || 0) + 1;
        messageRedactionCounts[pattern.name] = (messageRedactionCounts[pattern.name] || 0) + 1;
      });
      continue;
    }

    // Reset regex lastIndex for global patterns
    pattern.regex.lastIndex = 0;
    text = text.replace(pattern.regex, () => {
      redactionCounts[pattern.name] = (redactionCounts[pattern.name] || 0) + 1;
      messageRedactionCounts[pattern.name] = (messageRedactionCounts[pattern.name] || 0) + 1;
      return REDACTED_LABEL;
    });
  }
  return text;
}

function deepClone(obj) {
  if (obj === null || typeof obj !== 'object') return obj;
  if (Array.isArray(obj)) return obj.map(deepClone);
  const cloned = {};
  for (const key of Object.keys(obj)) {
    cloned[key] = deepClone(obj[key]);
  }
  return cloned;
}
