import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';

// Import the compiled database boundary under Node's real ESM loader. This
// catches CommonJS named-import interop regressions that TypeScript can type
// check but the production `node dist/*.js` entry points cannot execute.
await import(pathToFileURL(resolve('dist/db.js')).href);
process.stdout.write('Compiled production database module imports successfully.\n');
