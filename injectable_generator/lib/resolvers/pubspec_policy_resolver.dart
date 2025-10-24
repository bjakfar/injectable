import 'package:collection/collection.dart';
import 'package:injectable_generator/utils.dart';
import 'package:yaml/yaml.dart';

typedef ModuleInclusionData = ({bool isIncluded, String module});

/// Returns iterable of adapters' module names either by specifying a [key] or direct passing of [adapters].
/// [isIncluded] may be given if modules should be filtered by their inclusion tag.
Iterable<String> getAdapterModulesBy(ModulePolicyResult modulePolicyResult,
    {String? key, Iterable<ModuleInclusionData>? adapters, bool? isIncluded}) {
  if ((key == null) == (adapters == null)) throw ArgumentError('Provider either key or values.');

  bool predicateInclusion(ModuleInclusionData element) => isIncluded == null || element.isIncluded == isIncluded;

  if (key != null) {
    return modulePolicyResult._groupedModules[key]
            ?.where((adapter) => predicateInclusion(adapter))
            .map((adapter) => adapter.module) ??
        [];
  }

  if (adapters != null) {
    return adapters.where((adapter) => predicateInclusion(adapter)).map((adapter) => adapter.module);
  }

  throw StateError('This should never happen by exhaustiveness.');
}

class ModulePolicyResult {
  final Map<String, List<ModuleInclusionData>> _groupedModules = {};

  ModulePolicyResult(Map<String, List<ModuleInclusionData>> groupedModules) {
    _groupedModules.addAll(groupedModules);
  }

  factory ModulePolicyResult.empty() => ModulePolicyResult({});

  late final Map<String, Iterable<String>> groupedExcludedModules = Map.fromEntries(
    _groupedModules.entries.map(
      (entry) => MapEntry(
        entry.key,
        entry.value.where((value) => value.isIncluded == false).map((value) => value.module),
      ),
    ),
  );

  late final Map<String, Iterable<String>> groupedIncludedModules = Map.fromEntries(
    _groupedModules.entries.map(
      (entry) => MapEntry(
        entry.key,
        entry.value.where((value) => value.isIncluded).map((value) => value.module),
      ),
    ),
  );

  Iterable<String> get keys => _groupedModules.keys;

  /// Returns flattened underlying map to list of all ports and adapter modules irregardless of inclusion tag.
  Iterable<String> get allReferencedMicroModules => _groupedModules.keys.followedBy(
        getAdapterModulesBy(this, adapters: _groupedModules.values.flattened),
      );

  @override
  String toString() {
    return 'ModulePolicyResult{_groupedModules: $_groupedModules, groupedExcludedModules: $groupedExcludedModules, groupedIncludedModules: $groupedIncludedModules}';
  }
}

class PubspecPolicyResolver {
  final YamlMap _pubspecFileContent;
  final String _policyKey;

  PubspecPolicyResolver(String yamlFileContent, String? policyKey)
      : _pubspecFileContent = loadYaml(yamlFileContent),
        _policyKey = policyKey ?? 'policy';

  /// Throws FormatException if pubspec file content has no policy key.
  ModulePolicyResult get modulePolicyResult {
    if (!_pubspecFileContent.containsKey(_policyKey)) {
      throw FormatException('Pubspec file in bootstrapping module has no policy key $_policyKey');
    }

    final result = <String, List<ModuleInclusionData>>{};
    final policySection = _pubspecFileContent[_policyKey] as YamlMap;
    final ports = policySection.keys;

    for (final port in ports) {
      throwIf(policySection[port] is! YamlMap, "Module substitution policy section in pubspec.yaml is not a map.");

      result[port as String] = [];
      final adapterSelection = policySection[port] as YamlMap;

      final includedAdapters = adapterSelection.keys
          .where((adapterKey) => adapterSelection[adapterKey] is bool && adapterSelection[adapterKey])
          .toList()
          .cast<String>()
          .map((includedAdapterKey) => (isIncluded: true, module: includedAdapterKey));

      final excludedAdapters = adapterSelection.keys
          .where((adapterKey) => adapterSelection[adapterKey] is bool && adapterSelection[adapterKey] == false)
          .toList()
          .cast<String>()
          .map((includedAdapterKey) => (isIncluded: false, module: includedAdapterKey));

      result[port]!.addAll(includedAdapters.followedBy(excludedAdapters));
    }

    print(ModulePolicyResult(result));
    return ModulePolicyResult(result);
  }

  // /// Returns parsed map:
  // ///   Key: interface providing micro module
  // ///   Value: list of micro modules that shall be excluded from DI
  // ///
  // /// As proper yaml parsing is not being used, a fixed structure for the yaml file content will be assumed,
  // /// e.g.:
  // /// module_key:
  // ///   implementing_module_1: false
  // ///   implementing_module_2:
  // ///     true
  // ///
  // /// The algorithm implemented herein was built upon the assumed syntax restriction described above.
  // /// If the syntax restrictions are not adhered to in the given file, the algorithm will behave unpredictably.
  // ModulePolicyResult get modulePolicyResult {
  //   final result = <String, List<({bool isIncluded, String module})>>{};
  //   final copiedLines = _injectableYamlLines.toList();
  //
  //   var currentKey = '';
  //   for (final (lineIndex, line) in copiedLines.indexed) {
  //     // Line contains only a boolean value
  //     final trimmedLine = line.trim();
  //     if (trimmedLine.isEmpty || _bools.contains(trimmedLine.toLowerCase())) {
  //       continue;
  //     }
  //
  //     // No preceding whitespaces <=> line contains some key module
  //     if (line.startsWith(RegExp(_anyWhitespace)) == false) {
  //       currentKey = trimmedLine.replaceAll(':', '');
  //       result[currentKey] = [];
  //       continue;
  //     }
  //
  //     // If bool value has a preceding colon, assume that it is located on the same line as the
  //     // declared implementing module.
  //
  //     // Ignore implementing modules when they shall be included. Only modules set to "false" will
  //     // be added as values to the result map corresponding to the superordinate module (key) to
  //     // remove them later in the code generation process.
  //
  //     if (_contains(line, RegExp(_boolWithPrecedingColon(_true))) ||
  //         (lineIndex < copiedLines.length - 1 && copiedLines[lineIndex + 1].trim().toLowerCase() == _true)) {
  //       result[currentKey]!.add(_toModuleInclusionData(true, line));
  //       continue;
  //     }
  //
  //     result[currentKey]!.add(_toModuleInclusionData(false, line));
  //   }
  //
  //   print(ModulePolicyResult(result));
  //   return ModulePolicyResult(result);
  // }
  //
  // static ModuleInclusionData _toModuleInclusionData(bool isIncluded, String line) => (
  //       isIncluded: isIncluded,
  //       module: line.split(':')[0].trim(),
  //     );
}
