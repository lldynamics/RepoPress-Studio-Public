import { WorkbenchError } from './errors.mjs';

export function computeCapabilities({
  mode = 'source-only',
  site = null,
  isPlainLanHTTP = false,
  persistentDB = false,
  siteCount = 1,
  modules = {},
  allowWorkspaceBackup = false,
  aiConfigured = false
}) {
  if (mode === 'source-only') {
    return {
      structuredFrontMatter: false,
      preview: false,
      outline: false,
      tableEdit: false,
      completions: false,
      snapshots: false,
      recycleBin: false,
      localDrafts: false,
      mediaUpload: false,
      singlePublish: false,
      publishAll: false,
      buildCheck: false,
      conflictResolve: false,
      siteSwitch: false,
      ai: false,
      aiModuleEnabled: false,
      preflight: false,
      rememberDevice: false,
      plainHTTP: Boolean(isPlainLanHTTP)
    };
  }

  const siteCaps = site?.capabilities || {};
  const highRiskAllowed = !isPlainLanHTTP;
  const siteOperations = highRiskAllowed && modules.site !== false;

  return {
    structuredFrontMatter: true,
    preview: true,
    outline: true,
    tableEdit: true,
    completions: true,
    snapshots: true,
    recycleBin: Boolean(persistentDB),
    workspaceBackup: Boolean(siteOperations && persistentDB && allowWorkspaceBackup),
    localDrafts: true,
    mediaUpload: Boolean(modules.images !== false && site),
    singlePublish: Boolean(highRiskAllowed && siteCaps.allowGitPush),
    publishAll: Boolean(siteOperations && siteCaps.allowPublishAll),
    buildCheck: Boolean(siteOperations && siteCaps.allowBuildCheck && siteCaps.buildCommand),
    conflictResolve: Boolean(siteOperations && site?.hasGit),
    siteSwitch: Boolean(siteOperations && siteCount > 1 && siteCaps.allowSiteSwitch !== false),
    ai: Boolean(modules.ai !== false && aiConfigured),
    aiModuleEnabled: Boolean(modules.ai !== false),
    preflight: true,
    rememberDevice: Boolean(persistentDB),
    plainHTTP: Boolean(isPlainLanHTTP)
  };
}

export function assertCapability(capabilities, name, message) {
  if (!capabilities?.[name]) {
    throw new WorkbenchError(403, message || `The "${name}" capability is disabled for this connection or site.`);
  }
}
