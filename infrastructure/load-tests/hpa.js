// Controlled load for the HPA check: catalogue pages through the frontend nginx
// and a public API route that reads PostgreSQL. It only sends GET requests.
import http from 'k6/http';
import { check, sleep } from 'k6';

const baseUrl = __ENV.BASE_URL;
const peakUsers = Number(__ENV.PEAK_USERS || 60);
// One visit: the page, then several catalogue reads over the same connection.
const visit = ['/', ...Array(5).fill('/api/categories')];

export const options = {
  // Each iteration is a new visitor with its own connection. A kept-alive
  // connection stays on one frontend pod and would never reach the new ones.
  noVUConnectionReuse: true,
  stages: [
    { duration: '30s', target: peakUsers },
    { duration: '3m', target: peakUsers },
    { duration: '15s', target: 0 },
  ],
  thresholds: {
    http_req_failed: ['rate<0.01'],
    checks: ['rate>0.99'],
  },
};

export default function () {
  for (const path of visit) {
    check(http.get(`${baseUrl}${path}`), { 'status is 200': (r) => r.status === 200 });
  }
  // The pause keeps new connections per second below what the ephemeral ports
  // of a single load generator allow (about 470/s on Linux defaults).
  sleep(0.3);
}
