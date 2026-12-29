import net from 'node:net';

export function isPrivateOrLoopbackAddress(address) {
  if (typeof address !== 'string') return false;
  const value = address.toLowerCase().replace(/^\[|\]$/g, '');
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

export function parsePort(value, fallback) {
  const number = value === undefined || value === '' ? fallback : Number(value);
  if (!Number.isInteger(number) || number < 1 || number > 65535) {
    throw new Error('Private service port configuration is invalid');
  }
  return number;
}
