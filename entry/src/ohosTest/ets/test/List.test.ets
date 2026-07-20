import { describe, it } from '@ohos/hypium';
import { DOMAIN_CONTRACT_CASES } from './DomainContractCases';
import { INFRASTRUCTURE_CONTRACT_CASES } from './InfrastructureContractCases';
import { PERSISTENCE_CONTRACT_CASES } from './PersistenceContractCases';
import { CONFIGURATION_CONTRACT_CASES } from './ConfigurationContractCases';
import { STREAMING_CONTRACT_CASES } from './StreamingContractCases';
import { CHAT_ORCHESTRATOR_CONTRACT_CASES } from './ChatOrchestratorContractCases';
import { CHAT_UI_CONTRACT_CASES } from './ChatUiContractCases';
import { USAGE_STATISTICS_CONTRACT_CASES } from './UsageStatisticsContractCases';
import { MEDIA_CONTRACT_CASES } from './MediaContractCases';
import { platformSecuritySmokeSuite } from './PlatformSecuritySmoke.test';
import { platformPersistenceSmokeSuite } from './PlatformPersistenceSmoke.test';
import { platformMediaSmokeSuite } from './PlatformMediaSmoke.test';

export default function domainContractSuite(): void {
  describe('Tangbao domain contracts', () => {
    for (let index = 0; index < DOMAIN_CONTRACT_CASES.length; index += 1) {
      const testCase = DOMAIN_CONTRACT_CASES[index];
      it(testCase.name, 0, testCase.verify);
    }
  });
  describe('Tangbao security and preferences contracts', () => {
    for (let index = 0; index < INFRASTRUCTURE_CONTRACT_CASES.length; index += 1) {
      const testCase = INFRASTRUCTURE_CONTRACT_CASES[index];
      it(testCase.name, 0, async () => {
        await testCase.verify();
      });
    }
  });
  describe('Tangbao persistence contracts', () => {
    for (let index = 0; index < PERSISTENCE_CONTRACT_CASES.length; index += 1) {
      const testCase = PERSISTENCE_CONTRACT_CASES[index];
      it(testCase.name, 0, async () => {
        await testCase.verify();
      });
    }
  });
  describe('Tangbao configuration contracts', () => {
    for (let index = 0; index < CONFIGURATION_CONTRACT_CASES.length; index += 1) {
      const testCase = CONFIGURATION_CONTRACT_CASES[index];
      it(testCase.name, 0, async () => {
        await testCase.verify();
      });
    }
  });
  describe('Tangbao Responses streaming contracts', () => {
    for (let index = 0; index < STREAMING_CONTRACT_CASES.length; index += 1) {
      const testCase = STREAMING_CONTRACT_CASES[index];
      it(testCase.name, 0, async () => {
        await testCase.verify();
      });
    }
  });
  describe('Tangbao chat orchestration contracts', () => {
    for (let index = 0; index < CHAT_ORCHESTRATOR_CONTRACT_CASES.length; index += 1) {
      const testCase = CHAT_ORCHESTRATOR_CONTRACT_CASES[index];
      it(testCase.name, 0, async () => {
        await testCase.verify();
      });
    }
  });
  describe('Tangbao chat UI contracts', () => {
    for (let index = 0; index < CHAT_UI_CONTRACT_CASES.length; index += 1) {
      const testCase = CHAT_UI_CONTRACT_CASES[index];
      it(testCase.name, 0, testCase.verify);
    }
  });
  describe('Tangbao local usage contracts', () => {
    for (let index = 0; index < USAGE_STATISTICS_CONTRACT_CASES.length; index += 1) {
      const testCase = USAGE_STATISTICS_CONTRACT_CASES[index];
      it(testCase.name, 0, async () => {
        await testCase.verify();
      });
    }
  });
  describe('Tangbao media acquisition and normalisation contracts', () => {
    for (let index = 0; index < MEDIA_CONTRACT_CASES.length; index += 1) {
      const testCase = MEDIA_CONTRACT_CASES[index];
      it(testCase.name, 0, async () => {
        await testCase.verify();
      });
    }
  });
  platformSecuritySmokeSuite();
  platformPersistenceSmokeSuite();
  platformMediaSmokeSuite();
}
