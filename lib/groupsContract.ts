import { arcDeployments, legacyDeployments } from './deployments';
import { GROUP_MESSAGE_FEE, arcanumContracts } from 'arcanum-chat-sdk/contracts';

export const arcanumGroupsAddress = arcDeployments.groups.address;
export const arcanumGroupsAbi = arcanumContracts.groups.abi;
export const isArcanumGroupsConfigured = true;
export const groupMessageFee = GROUP_MESSAGE_FEE;
export const groupMessageFeeLabel = '0.05 USDC';
export type { GroupMessageRecord, GroupRecord } from 'arcanum-chat-sdk';
/** Earlier Groups contract, read-only (history). Undefined when there is none. */
export const legacyGroupsAddress = legacyDeployments.groups?.address;
