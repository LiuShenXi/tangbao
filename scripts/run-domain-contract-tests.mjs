import fs from 'node:fs';
import Module from 'node:module';
import path from 'node:path';
import process from 'node:process';
import { createRequire } from 'node:module';
import { TextDecoder as NodeTextDecoder, TextEncoder as NodeTextEncoder } from 'node:util';

const require = createRequire(import.meta.url);
const devEcoHome = process.env.DEVECOSTUDIO_HOME ?? 'C:\\Program Files\\Huawei\\DevEco Studio';
const typescriptCandidates = [
  path.join(devEcoHome, 'tools', 'hvigor', 'hvigor', 'node_modules', 'typescript', 'lib', 'typescript.js'),
  path.join(devEcoHome, 'tools', 'hvigor', 'node_modules', 'typescript', 'lib', 'typescript.js'),
  path.join(devEcoHome, 'sdk', 'default', 'openharmony', 'ets', 'build-tools', 'ets-loader', 'node_modules', 'typescript', 'lib', 'typescript.js')
];
const typescriptPath = typescriptCandidates.find((candidate) => fs.existsSync(candidate));

if (typescriptPath === undefined) {
  throw new Error(`DevEco TypeScript compiler was not found. Set DEVECOSTUDIO_HOME to DevEco Studio 6.1.1.`);
}

const ts = require(typescriptPath);
const originalLoad = Module._load;
class ArkTsTextDecoderShim {
  constructor(encoding = 'utf-8', options = {}) {
    this.decoder = new NodeTextDecoder(encoding, options);
  }

  static create(encoding = 'utf-8', options = {}) {
    return new ArkTsTextDecoderShim(encoding, options);
  }

  decodeToString(input, options = {}) {
    return this.decoder.decode(input, options);
  }
}
class ArkTsTextEncoderShim {
  constructor() {
    this.encoder = new NodeTextEncoder();
  }

  encodeInto(value) {
    return this.encoder.encode(value);
  }
}
Module._load = function loadArkTsKit(request, parent, isMain) {
  if (request === '@kit.ArkTS') {
    return { util: { TextDecoder: ArkTsTextDecoderShim, TextEncoder: ArkTsTextEncoderShim } };
  }
  if (request === '@kit.PerformanceAnalysisKit') {
    return { hilog: { debug() {}, info() {}, warn() {}, error() {}, fatal() {}, isLoggable() { return false; } } };
  }
  if (request === '@kit.NetworkKit') {
    return {
      http: {
        RequestMethod: { GET: 0, POST: 1, PUT: 2, DELETE: 3 },
        createHttp() { throw new Error('NetworkKit must not be used by a fake-backed domain contract case.'); }
      }
    };
  }
  return originalLoad.call(this, request, parent, isMain);
};
Module._extensions['.ets'] = (module, filename) => {
  const source = fs.readFileSync(filename, 'utf8');
  const output = ts.transpileModule(source, {
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2020,
      esModuleInterop: true
    },
    fileName: filename
  });
  module._compile(output.outputText, filename);
};

const { DOMAIN_CONTRACT_CASES } = require('../entry/src/ohosTest/ets/test/DomainContractCases.ets');
const { INFRASTRUCTURE_CONTRACT_CASES } = require('../entry/src/ohosTest/ets/test/InfrastructureContractCases.ets');
const { PERSISTENCE_CONTRACT_CASES } = require('../entry/src/ohosTest/ets/test/PersistenceContractCases.ets');
const { CONFIGURATION_CONTRACT_CASES } = require('../entry/src/ohosTest/ets/test/ConfigurationContractCases.ets');
const { STREAMING_CONTRACT_CASES } = require('../entry/src/ohosTest/ets/test/StreamingContractCases.ets');
const { CHAT_ORCHESTRATOR_CONTRACT_CASES } = require('../entry/src/ohosTest/ets/test/ChatOrchestratorContractCases.ets');
const { CHAT_UI_CONTRACT_CASES } = require('../entry/src/ohosTest/ets/test/ChatUiContractCases.ets');
const { USAGE_STATISTICS_CONTRACT_CASES } = require('../entry/src/ohosTest/ets/test/UsageStatisticsContractCases.ets');
const { MEDIA_CONTRACT_CASES } = require('../entry/src/ohosTest/ets/test/MediaContractCases.ets');

for (const testCase of DOMAIN_CONTRACT_CASES) {
  testCase.verify();
  process.stdout.write(`PASS ${testCase.name}\n`);
}

for (const testCase of INFRASTRUCTURE_CONTRACT_CASES) {
  await testCase.verify();
  process.stdout.write(`PASS ${testCase.name}\n`);
}

for (const testCase of PERSISTENCE_CONTRACT_CASES) {
  await testCase.verify();
  process.stdout.write(`PASS ${testCase.name}\n`);
}

for (const testCase of CONFIGURATION_CONTRACT_CASES) {
  await testCase.verify();
  process.stdout.write(`PASS ${testCase.name}\n`);
}

for (const testCase of STREAMING_CONTRACT_CASES) {
  await testCase.verify();
  process.stdout.write(`PASS ${testCase.name}\n`);
}

for (const testCase of CHAT_ORCHESTRATOR_CONTRACT_CASES) {
  await testCase.verify();
  process.stdout.write(`PASS ${testCase.name}\n`);
}

for (const testCase of CHAT_UI_CONTRACT_CASES) {
  testCase.verify();
  process.stdout.write(`PASS ${testCase.name}\n`);
}

for (const testCase of USAGE_STATISTICS_CONTRACT_CASES) {
  await testCase.verify();
  process.stdout.write(`PASS ${testCase.name}\n`);
}

for (const testCase of MEDIA_CONTRACT_CASES) {
  await testCase.verify();
  process.stdout.write(`PASS ${testCase.name}\n`);
}

process.stdout.write(`PASS ${DOMAIN_CONTRACT_CASES.length + INFRASTRUCTURE_CONTRACT_CASES.length + PERSISTENCE_CONTRACT_CASES.length + CONFIGURATION_CONTRACT_CASES.length + STREAMING_CONTRACT_CASES.length + CHAT_ORCHESTRATOR_CONTRACT_CASES.length + CHAT_UI_CONTRACT_CASES.length + USAGE_STATISTICS_CONTRACT_CASES.length + MEDIA_CONTRACT_CASES.length} domain and infrastructure contract cases\n`);
