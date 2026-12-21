import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/lan_mesh_module_policy.dart';

void main() {
  test('describes every Android module and separates unsupported modules', () {
    expect(meshModuleDescriptors.length, MeshModule.values.length);
    expect(meshModuleDescriptors.keys, containsAll(MeshModule.values));
    expect(
      meshModuleDescriptor(MeshModule.history).support,
      MeshModuleSupport.mapped,
    );
    expect(
      meshModuleDescriptor(MeshModule.loginState).support,
      MeshModuleSupport.optIn,
    );
    expect(
      meshModuleDescriptor(MeshModule.config).support,
      MeshModuleSupport.optIn,
    );
    expect(
      meshModuleDescriptor(MeshModule.mpvConfig).support,
      MeshModuleSupport.unsupported,
    );
    expect(
      meshModuleDescriptor(MeshModule.remoteRelay).support,
      MeshModuleSupport.unsupported,
    );
  });

  test('desktop defaults exclude credentials and unsupported modules', () {
    expect(
      meshDefaultModules,
      containsAll(<MeshModule>{MeshModule.history, MeshModule.keep}),
    );
    expect(meshDefaultModules, isNot(contains(MeshModule.config)));
    expect(meshDefaultModules, isNot(contains(MeshModule.loginState)));
    expect(meshDefaultModules, isNot(contains(MeshModule.mpvConfig)));
    expect(meshSettingsAllowlist, contains('theme_mode'));
    expect(meshSettingsAllowlist, isNot(contains('themeMode')));
    expect(meshSettingsAllowlist, isNot(contains('tmdb_config')));
  });

  test(
    'selection rejects unsupported modules unless explicitly acknowledged',
    () {
      expect(
        () => validateMeshModuleSelection({MeshModule.mpvConfig}),
        throwsArgumentError,
      );
      expect(
        validateMeshModuleSelection({
          MeshModule.mpvConfig,
        }, allowUnsupported: true),
        isEmpty,
      );
      expect(
        validateMeshModuleSelection({
          MeshModule.history,
          MeshModule.remoteRelay,
        }),
        {MeshModule.history},
      );
      expect(
        validateMeshModuleSelection({MeshModule.history, MeshModule.config}),
        {MeshModule.history, MeshModule.config},
      );
    },
  );
}
