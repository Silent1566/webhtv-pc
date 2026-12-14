#ifndef RUNNER_RENDERER_POLICY_H_
#define RUNNER_RENDERER_POLICY_H_

bool webhtv_should_enable_impeller(const char* override_value,
                                   const char* always_software,
                                   const char* renderer);

bool webhtv_resolve_enable_impeller();

#endif  // RUNNER_RENDERER_POLICY_H_
