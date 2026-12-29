import net from 'node:net';
import { domainToASCII } from 'node:url';
import { lookup as dnsLookup } from 'node:dns';

export function isPrivateOrLoopbackAddress(address) {
  if (typeof address !== 'string') return false;
  const value = address.toLowerCase().replace(/^\\[|\\]$/g, '');
  const family = net.isIP(value);
  if (family === 4) {
    const octets = value.split('.').map(Number);
    return (
      octets[0] === 10 ||
      (octets[0] === 172 && octets[1] >= 16 && octets[1] <= 31) ||
      (octets[0] === 192 && octets[1] === 168) ||
      octets[0] === 127
    );
  }
  if (family === 6) {
    return value === '::1' || value.startsWith('fc') || value.startsWith('fd');
  }
  return false;
}

export function isValidDnsHostname(hostname) {
  if (typeof hostname !== 'string' || hostname.length < 1 || hostname.length > 253) return false;
  if (net.isIP(hostname) !== 0 || hostname.endsWith('.')) return false;
  const ascii = domainToASCII(hostname);
  if (!ascii || ascii.length > 253) return false;
  return ascii.split('.').every((label) =>
    label.length >= 1 && label.length <= 63 &&
    /^[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?$/.test(label)
  );
}

// This callback is suitable for https.request({ lookup }). Every DNS answer is
// checked before Node is allowed to open a socket, preventing public/mixed DNS
// answers and DNS rebinding from bypassing the private-network boundary.
export function createPrivateDnsLookup(hostname, resolver = dnsLookup) {
  if (!isValidDnsHostname(hostname)) {
    throw new Error('Reconciliation worker hostname is invalid');
  }
  return (requestedHostname, options, callback) => {
    if (requestedHostname !== hostname) {
      const error = new Error('Reconciliation worker DNS lookup hostname changed');
      error.code = 'EACCES';
      callback(error);
      return;
    }
    resolver(hostname, { all: true, verbatim: true }, (error, records) => {
      if (error || !Array.isArray(records) || records.length === 0 ||
          records.some((record) => !record || !isPrivateOrLoopbackAddress(record.address))) {
        const denied = new Error('Reconciliation worker DNS did not resolve exclusively to private addresses');
        denied.code = 'EACCES';
        callback(denied);
        return;
      }
      callback(null, options?.all ? records : records[0].address, options?.all ? undefined : records[0].family);
    });
  };
}

export function parsePort(value, fallback) {
  const number = value === undefined || value === '' ? fallback : Number(value);
  if (!Number.isInteger(number) || number < 1 || number > 65535) {
    throw new Error('Private service port configuration is invalid');
  }
  return number;
}
