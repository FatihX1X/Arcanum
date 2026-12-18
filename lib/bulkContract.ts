import { arcDeployments, legacyDeployments } from './deployments';
import { arcanumContracts } from 'arcanum-chat-sdk/contracts';

export const arcanumBulkSenderAddress = arcDeployments.bulkSender.address;
export const arcanumBulkSenderAbi = arcanumContracts.bulkSender.abi;
export const isArcanumBulkSenderConfigured = true;
/** Earlier BulkSender contract, read-only (history). Undefined when there is none. */
export const legacyBulkSenderAddress = legacyDeployments.bulkSender?.address;
