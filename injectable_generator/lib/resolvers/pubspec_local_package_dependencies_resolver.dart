import 'package:yaml/yaml.dart';

class PubspecLocalPackageDependenciesResolver {
  final YamlMap _pubspecFileContent;
  static const _pubspecFileDependenciesKey = 'dependencies';
  static const _pubspecFilePathKey = 'path';

  PubspecLocalPackageDependenciesResolver(String yamlFileContent) : _pubspecFileContent = loadYaml(yamlFileContent);

  List<String> get resolvedDependencies {
    final YamlMap dependencies = _pubspecFileContent[_pubspecFileDependenciesKey];
    return dependencies.keys
        .where((key) => dependencies[key] is YamlMap && (dependencies[key] as YamlMap).containsKey(_pubspecFilePathKey))
        .toList()
        .cast<String>();
  }
}
