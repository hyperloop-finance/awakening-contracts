// Legacy alias: export the current versioned contract interface locally.
process.argv.push('--v2');
await import('./export-abis.mjs');
