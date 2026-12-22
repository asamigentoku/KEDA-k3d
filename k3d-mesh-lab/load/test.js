import http from 'k6/http';
import { check } from 'k6';

export const options = {
  scenarios: {
    api: {
      executor: 'constant-arrival-rate',
      rate: Number(__ENV.RATE || 30),
      timeUnit: '1s',
      duration: __ENV.DURATION || '3m',
      preAllocatedVUs: 15,
      maxVUs: 60,
    },
  },
  thresholds: { http_req_failed: ['rate<0.05'] },
};

export default function () {
  const res = http.get('http://istio-ingress.istio-system.svc.cluster.local/get', {
    timeout: '5s',
  });
  check(res, { 'HTTP 200': r => r.status === 200 });
}
