/// Populated by the existing build scripts; no repository or machine paths.
const diagnosticBuildIdentity = <String, String>{
  'commit': String.fromEnvironment(
    'ASTERLINK_BUILD_COMMIT',
    defaultValue: 'unknown',
  ),
  'buildId': String.fromEnvironment(
    'ASTERLINK_BUILD_ID',
    defaultValue: 'local',
  ),
};
