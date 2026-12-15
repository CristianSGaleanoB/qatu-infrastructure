// Full buyer journey through the frontend nginx (which proxies /api): anonymous
// visitors browse the catalogue, authenticated buyers purchase, and a flash sale
// makes many buyers compete for a small stock. Run it with checkout.sh, which
// seeds the data and mints the custom tokens this script reads.
import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';

const baseUrl = __ENV.BASE_URL;
const apiKey = __ENV.FIREBASE_WEB_API_KEY;
const tokensFile = __ENV.TOKENS_FILE;
const summaryFile = __ENV.SUMMARY_FILE || 'summary.json';
const peakVisitors = Number(__ENV.PEAK_VISITORS || 60);
const peakBuyers = Number(__ENV.PEAK_BUYERS || 30);
// Custom tokens of the seeded buyers (a JSON array), exchanged in setup().
const customTokens = tokensFile ? JSON.parse(open(tokensFile)) : [];

const flashBuyers = customTokens.length || peakBuyers;

const exchangeUrl = 'https://identitytoolkit.googleapis.com/v1/accounts:signInWithCustomToken';
const searchTerms = ['Loadtest', 'Product 1', 'Flash', 'Category 3'];

const purchasesCreated = new Counter('purchases_created');
const purchasesOutOfStock = new Counter('purchases_out_of_stock');
// No HTTP answer at all: the purchase may or may not have been stored.
const purchasesUnknown = new Counter('purchases_unknown');
const purchaseFailed = new Rate('purchase_failed');
const purchaseDuration = new Trend('purchase_duration', true);

// Ramp up, sustained peak, a spike at twice the peak, recovery, ramp down:
// 8 minutes in total. Each factor multiplies the scenario peak.
const profile = [
  ['1m', 1],
  ['3m30s', 1],
  ['20s', 2],
  ['40s', 2],
  ['1m', 0.4],
  ['1m', 0.4],
  ['30s', 0],
];
const stagesFor = (peak) => profile.map(([duration, factor]) => ({ duration, target: Math.round(peak * factor) }));

// The kind tag separates application traffic from the token exchange and the
// setup reads, so the thresholds below only judge what the cluster serves.
const scenario = (exec, extra) => ({
  executor: 'ramping-vus',
  exec,
  startVUs: 0,
  gracefulRampDown: '10s',
  tags: { kind: 'app' },
  ...extra,
});

export const options = {
  // The token exchange of many buyers can take longer than the default minute.
  setupTimeout: '5m',
  // Each iteration is a new visitor with its own connection. A kept-alive
  // connection stays on one pod and would never reach the new ones.
  noVUConnectionReuse: true,
  scenarios: {
    visitors: scenario('visitors', { stages: stagesFor(peakVisitors) }),
    buyers: scenario('buyers', { stages: stagesFor(peakBuyers) }),
    // Starts inside the sustained peak. One VU per seeded buyer, so every
    // buyer wants the same product at the same time.
    flash_sale: scenario('flashSale', {
      startTime: '2m',
      stages: [
        { duration: '10s', target: flashBuyers },
        { duration: '40s', target: flashBuyers },
        { duration: '10s', target: 0 },
      ],
    }),
  },
  thresholds: {
    // A 409 in the flash sale is an expected answer, not a failed request.
    'http_req_failed{kind:app}': ['rate<0.01'],
    'http_req_duration{kind:app}': ['p(95)<2000'],
    'http_reqs{kind:app}': ['count>0'],
    checks: ['rate>0.99'],
    purchase_failed: ['rate<0.01'],
  },
};

const pick = (list) => list[Math.floor(Math.random() * list.length)];
const authHeaders = (data) => ({
  Authorization: `Bearer ${data.tokens[(__VU - 1) % data.tokens.length]}`,
  'Content-Type': 'application/json',
});
const get = (path, name, headers) => http.get(`${baseUrl}${path}`, { headers, tags: { name } });
const ok200 = { 'status is 200': (r) => r.status === 200 };

export function setup() {
  if (!apiKey) throw new Error('FIREBASE_WEB_API_KEY is not set.');
  if (customTokens.length === 0) throw new Error('No custom tokens were provided in TOKENS_FILE.');

  const responses = http.batch(
    customTokens.map((token) => [
      'POST',
      exchangeUrl,
      JSON.stringify({ token, returnSecureToken: true }),
      // The key travels as a header, so a network error cannot print it in a URL.
      { headers: { 'Content-Type': 'application/json', 'X-Goog-Api-Key': apiKey }, tags: { kind: 'auth', name: 'token-exchange' } },
    ]),
  );
  const tokens = responses.map((res, i) => {
    let idToken;
    let reason = '';
    try {
      const body = res.json();
      idToken = body.idToken;
      reason = body.error && body.error.message ? `: ${body.error.message}` : '';
    } catch (e) {
      reason = ': unreadable answer';
    }
    if (res.status !== 200 || !idToken) {
      throw new Error(`Firebase token exchange failed for buyer ${i + 1} (HTTP ${res.status}${reason}).`);
    }
    return idToken;
  });

  // The listing returns at most 100 products per page and no total, so read
  // pages until one is short. Only the seeded products are used.
  const productIds = [];
  let flashId;
  for (let page = 1; page <= 20; page++) {
    const res = http.get(`${baseUrl}/api/products?page=${page}&pageSize=100`, { tags: { kind: 'setup' } });
    if (res.status !== 200) throw new Error(`Listing products failed (HTTP ${res.status}).`);
    const items = res.json('data');
    for (const item of items) {
      const name = item.attributes.name;
      if (name === 'Flash Sale Loadtest') flashId = item.id;
      else if (name.startsWith('Loadtest Product ') && !productIds.includes(item.id)) productIds.push(item.id);
    }
    if (items.length < 100) break;
  }
  if (!flashId || productIds.length === 0) {
    throw new Error(`The seeded catalogue was not found (${productIds.length} products, flash sale ${flashId ? 'found' : 'missing'}).`);
  }
  return { tokens, productIds, flashId };
}

export function visitors(data) {
  const id = pick(data.productIds);
  check(get('/', 'GET /'), ok200);
  check(get('/api/categories', 'GET /api/categories'), ok200);
  check(get(`/api/products?page=${1 + Math.floor(Math.random() * 5)}&pageSize=20`, 'GET /api/products'), ok200);
  check(get(`/api/products/search?q=${encodeURIComponent(pick(searchTerms))}`, 'GET /api/products/search'), ok200);
  check(get(`/api/products/${id}`, 'GET /api/products/:id'), ok200);
  check(get(`/api/products/${id}/ratings`, 'GET /api/products/:id/ratings'), ok200);
  // The pause keeps new connections per second below what the ephemeral ports
  // of a single load generator allow (about 470/s on Linux defaults).
  sleep(0.3);
}

// Both buy with one POST. 201 is a sale; 409 means the stock ran out.
function purchase(headers, productId, quantity, flash) {
  const params = { headers, tags: { name: 'POST /api/purchases' } };
  if (flash) params.responseCallback = http.expectedStatuses(201, 409);
  const res = http.post(`${baseUrl}/api/purchases`, JSON.stringify({ productId, quantity }), params);
  purchaseDuration.add(res.timings.duration);
  if (res.status === 201) purchasesCreated.add(1);
  if (res.status === 409) purchasesOutOfStock.add(1);
  if (res.status === 0) purchasesUnknown.add(1);
  const expected = res.status === 201 || (flash && res.status === 409);
  purchaseFailed.add(!expected);
  check(res, { 'purchase answered as expected': () => expected });
}

export function buyers(data) {
  const headers = authHeaders(data);
  const id = pick(data.productIds);
  check(get('/api/users/me', 'GET /api/users/me', headers), ok200);
  check(get(`/api/products/${id}`, 'GET /api/products/:id', headers), ok200);
  purchase(headers, id, 1 + Math.floor(Math.random() * 3), false);
  sleep(0.5);
}

export function flashSale(data) {
  purchase(authHeaders(data), data.flashId, 1, true);
  sleep(0.2);
}

const value = (data, metric, field, fallback = 0) => {
  const m = data.metrics[metric];
  return m && m.values[field] !== undefined ? m.values[field] : fallback;
};
const num = (n, digits = 2) => Number(n).toFixed(digits);

function textSummary(data) {
  const app = 'http_req_failed{kind:app}';
  const lat = 'http_req_duration{kind:app}';
  const lines = [
    `duration: ${num(data.state.testRunDurationMs / 1000, 0)} s, peak VUs: ${value(data, 'vus_max', 'max')}`,
    `application requests: ${value(data, 'http_reqs{kind:app}', 'count')} (${num(value(data, 'http_reqs{kind:app}', 'rate'))}/s)`,
    `failed requests: ${num(value(data, app, 'rate') * 100)} %`,
    `latency ms: avg ${num(value(data, lat, 'avg'))}, p90 ${num(value(data, lat, 'p(90)'))}, p95 ${num(value(data, lat, 'p(95)'))}, max ${num(value(data, lat, 'max'))}`,
    `checks passed: ${num(value(data, 'checks', 'rate') * 100)} %`,
    `purchases created: ${value(data, 'purchases_created', 'count')} (${num(value(data, 'purchases_created', 'rate'))}/s)`,
    `purchases out of stock (409): ${value(data, 'purchases_out_of_stock', 'count')}`,
    `purchases failed: ${num(value(data, 'purchase_failed', 'rate') * 100)} %`,
    `purchase latency ms: p95 ${num(value(data, 'purchase_duration', 'p(95)'))}`,
    'thresholds:',
  ];
  for (const [name, metric] of Object.entries(data.metrics)) {
    for (const [expression, result] of Object.entries(metric.thresholds || {})) {
      lines.push(`  ${result.ok ? 'PASS' : 'FAIL'} ${name} ${expression}`);
    }
  }
  return `${lines.join('\n')}\n`;
}

export function handleSummary(data) {
  // Defining handleSummary replaces the default end-of-test report. The setup
  // data holds the buyers' ID tokens, which must not reach the results file.
  const { setup_data: _tokens, ...report } = data;
  return { stdout: textSummary(data), [summaryFile]: JSON.stringify(report, null, 2) };
}
