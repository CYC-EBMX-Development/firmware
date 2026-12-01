#ifndef RUNNER_UPDATE_HANDOFF_H_
#define RUNNER_UPDATE_HANDOFF_H_

#include <string>

enum class UpdateHandoff { kReady, kInvalidInstaller, kLaunchFailed };

UpdateHandoff StartInstallerAfterExit(const std::string& path,
                                      const std::string& sha256);

#endif  // RUNNER_UPDATE_HANDOFF_H_
