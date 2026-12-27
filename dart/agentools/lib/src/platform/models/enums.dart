enum ModelCapability {
  text,
  references,
  vision,
  audio,
  tools,
  structuredOutput,
  streaming,
  cache,
  continuation,
  providerOptions,
}

enum CapabilitySupport { supported, unsupported, unknown }

enum CapabilityEvidenceTier { unverified, documented, probeVerified }

enum ModelContentKind { text, ref, image, audio }

enum ModelRole { user, assistant, tool }

enum ModelFinishReason {
  completed,
  toolProposal,
  length,
  refusal,
  cancelled,
  error,
  unknown,
}

enum ModelEventKind { started, textDelta, proposalDelta, usage, terminal }

enum ModelCacheMode { bypass, prefer, require }

enum ModelCertainty { known, unknown }

enum ModelRetryClass {
  never,
  safeSameKey,
  statusLookup,
  newInvocation,
  afterPolicyRefresh,
  manual,
}

enum VisionDetail { auto, low, high }
