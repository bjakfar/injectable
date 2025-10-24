import 'dart:async';
import 'dart:convert';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/element/element2.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:build/build.dart';
import 'package:collection/collection.dart';
import 'package:glob/glob.dart';
import 'package:glob/list_local_fs.dart';
import 'package:injectable/injectable.dart';
import 'package:injectable_generator/resolvers/pubspec_policy_resolver.dart';
import 'package:path/path.dart';
import 'package:source_gen/source_gen.dart';

import '../models/dependency_config.dart';
import '../resolvers/pubspec_local_package_dependencies_resolver.dart';
import '../utils.dart';

typedef TypeNameAndUri = (String, Uri);

class InjectableHolisticGenerator extends GeneratorForAnnotation<PackageDependenciesLoader> {
  static const TypeChecker _requiredInterfaceChecker = TypeChecker.fromRuntime(RequiredInterface);

  RegExp? _classNameMatcher, _fileNameMatcher;
  final bool _autoRegister;

  late final String _bootstrapMicroModuleName;
  late final ModulePolicyResult _policyResult;

  static const _matchesMultiplePeriods = r'.*\..*\.+.*';

  InjectableHolisticGenerator(Map options) : _autoRegister = options['auto_register'] ?? false {
    if (_autoRegister) {
      if (options['class_name_pattern'] != null) {
        _classNameMatcher = RegExp(options['class_name_pattern']);
      }
      if (options['file_name_pattern'] != null) {
        _fileNameMatcher = RegExp(options['file_name_pattern']);
      }
    }
  }

  @override
  Future<String?> generateForAnnotatedElement(
    Element2 element,
    ConstantReader annotation,
    BuildStep buildStep,
  ) async {
    throwIf(
      element.library2 == null,
      'Annotated Element is null',
    );

    final libraryElement = element.library2!;
    final maybeBootstrapMicroModuleName = _resolveMicroModuleName(libraryElement);

    throwIf(
      maybeBootstrapMicroModuleName == null,
      'Could not resolve micro module name of package dependencies loader',
    );

    _bootstrapMicroModuleName = maybeBootstrapMicroModuleName!;

    final pubspecAssetId = AssetId(_bootstrapMicroModuleName, 'pubspec.yaml');

    throwIf(
      (await buildStep.canRead(pubspecAssetId)) == false,
      'Cannot read asset: $pubspecAssetId',
    );

    final maybeCustomPubspecPolicySectionName = annotation.peek('pubspecPolicySectionName')?.stringValue;

    final allResolvedMicroModules = PubspecLocalPackageDependenciesResolver(
      await buildStep.readAsString(pubspecAssetId),
    ).resolvedDependencies
      ..add(_bootstrapMicroModuleName);

    final microModulesToLibraryElements = await _resolveLibraryElementsInMicroModules(
      await _applyPolicyOrIgnore(
        allResolvedMicroModules,
        maybeCustomPubspecPolicySectionName,
        pubspecAssetId,
        buildStep,
      ),
    );

    final allLibraryElements = microModulesToLibraryElements.values.flattened.toList();

    final dependencyConfigs = (await Stream.fromIterable(allLibraryElements)
            .asyncMap(
              (libraryElement) => generateDependenciesJson(
                library: LibraryReader(libraryElement),
                libs: allLibraryElements,
                autoRegister: _autoRegister,
                classNameMatcher: _classNameMatcher,
                fileNameMatcher: _fileNameMatcher,
              ),
            )
            .toList() as Iterable<Iterable<DependencyConfig>>)
        .flattenedToList;

    return dependencyConfigs.isNotEmpty ? jsonEncode(dependencyConfigs) : null;
  }

  // Will return a map associating micro module names (key) to the corresponding list of library elements.
  Future<Map<String, List<LibraryElement2>>> _resolveLibraryElementsInMicroModules(
      Iterable<String> microModules) async {
    final microModuleToLibraryElements = <String, List<LibraryElement2>>{};
    for (final microModule in microModules) {
      final glob = Glob('**.dart');

      final allDartFilePathsInModule = await glob
          .list(
            root: current.replaceFirst('/$_bootstrapMicroModuleName', '/$microModule/lib'),
          )
          .map((fileSystemEntity) => fileSystemEntity.path)
          .where((path) => path.contains(RegExp(_matchesMultiplePeriods)) == false)
          .toList();

      microModuleToLibraryElements[microModule] = [];

      final analysisContextCollection = AnalysisContextCollection(includedPaths: allDartFilePathsInModule);

      AnalysisSession? currentAnalysisSession;
      for (final dartFilePath in allDartFilePathsInModule) {
        currentAnalysisSession ??= analysisContextCollection.contextFor(dartFilePath).currentSession;

        final maybeResolvedLibraryResult = await currentAnalysisSession.getResolvedLibrary(dartFilePath);
        if (maybeResolvedLibraryResult is! ResolvedLibraryResult) {
          throw 'Could not parse unit from path $dartFilePath in analysis session';
        }

        microModuleToLibraryElements[microModule]!.add(maybeResolvedLibraryResult.element2);
      }
    }
    _checkRequiredInterfacesByPolicy(microModuleToLibraryElements);
    return microModuleToLibraryElements;
  }

  String? _resolveMicroModuleName(LibraryElement2 libraryElement) {
    throwIf(
      libraryElement.firstFragment.libraryFragment == null,
      'Library Fragment of $libraryElement is null',
    );

    final uri = libraryElement.firstFragment.libraryFragment!.source.uri;

    if (uri.scheme != 'package') {
      return null;
    }

    return uri.pathSegments.first;
  }

  bool _anyUnresolved(Iterable<String> dependenciesToCheck, List<String> resolvedMicroModules) {
    return dependenciesToCheck.every((keyModule) => resolvedMicroModules.contains(keyModule)) == false;
  }

  Iterable<String> _filterUnresolved(Iterable<String> dependenciesToCheck, List<String> resolvedMicroModules) {
    return dependenciesToCheck.whereNot((keyModule) => resolvedMicroModules.contains(keyModule));
  }

  /// Excludes micro modules in [microModules] based on policy referenced by [maybePolicyAsset].
  /// If [buildStep] cannot read [maybePolicyAsset], the content of [microModules] will be returned unmodified.
  Future<Iterable<String>> _applyPolicyOrIgnore(
      List<String> microModules, String? policySectionName, AssetId pubspecAssetId, BuildStep buildStep) async {
    final copiedMicroModules = microModules;

    try {
      _policyResult = PubspecPolicyResolver(
        await buildStep.readAsString(pubspecAssetId),
        policySectionName,
      ).modulePolicyResult;
    } on FormatException catch (_) {
      // Pubspec file in bootstrapping module has no policy key
      _policyResult = ModulePolicyResult.empty();
      return copiedMicroModules;
    }

    final microModulesToBeExcluded = _policyResult.groupedExcludedModules.values.flattenedToList;
    final allPolicyReferencedMicroModules = _policyResult.allReferencedMicroModules;

    if (_policyResult.groupedIncludedModules.values.any((includedModules) => includedModules.length > 1)) {
      throw InvalidGenerationSourceError(
        'Cannot resolve policy with multiple chosen adapters for a port.',
      );
    }

    final intersectionOfAllAdapters = <String>{};
    if (_policyResult.keys.length > 1) {
      intersectionOfAllAdapters.addAll(
        _policyResult.keys
            .map((key) => getAdapterModulesBy(_policyResult, key: key).toSet())
            .reduce((value, element) => value.union(element)),
      );
    }

    // explicitly allowed according to theory
    // if (intersectionOfAllAdapters.isNotEmpty) {
    //   throw InvalidGenerationSourceError(
    //     'Cannot resolve policy with overlapping adapters',
    //   );
    // }

    if (_anyUnresolved(allPolicyReferencedMicroModules, copiedMicroModules)) {
      throw InvalidGenerationSourceError(
        'Could not resolve micro modules: ${_filterUnresolved(allPolicyReferencedMicroModules, copiedMicroModules).join(', ')}',
      );
    }

    // remove ports without any chosen adapter.
    // if an adapter has explicitly not been chosen, the port itself cannot be used as an adapter either
    final noAdapterPorts = _policyResult.groupedIncludedModules.entries.where((entry) => entry.value.isEmpty);
    if (noAdapterPorts.isNotEmpty) {
      copiedMicroModules.removeWhere((resolvedMicroModule) =>
          (noAdapterPorts.map((entry) => entry.key).contains(resolvedMicroModule)) ||
          noAdapterPorts
              .map((entry) => getAdapterModulesBy(_policyResult, key: entry.key, isIncluded: false))
              .flattened
              .contains(resolvedMicroModule));
    }

    copiedMicroModules.removeWhere((resolvedMicroModule) => microModulesToBeExcluded.contains(resolvedMicroModule));
    return copiedMicroModules;
  }

  void _checkRequiredInterfacesByPolicy(Map<String, List<LibraryElement2>> microModuleToLibraryElements) {
    // only consider ports with a chosen module
    final ports = _policyResult.keys.where((key) => _policyResult.groupedIncludedModules[key]?.isNotEmpty ?? false);
    for (final port in ports) {
      final portLibraryElements = microModuleToLibraryElements[port];

      throwIf(portLibraryElements == null, 'No associated library elements for $port (null check error).');

      final Set<TypeNameAndUri> requiredInterfaces = portLibraryElements!
          .map(
            (libs) => (libs.classes as List<InterfaceElement2>)
                .where((clazz) => _requiredInterfaceChecker.hasAnnotationOfExact(clazz))
                .map((clazz) => clazz.thisType)
                .map(_toTypeNameAndUri),
          )
          .flattenedToSet;

      final adapterLibraryElements = getAdapterModulesBy(_policyResult, key: port, isIncluded: true).map((adapter) {
        final libraryElements = microModuleToLibraryElements[adapter];
        throwIf(
          libraryElements == null,
          '$adapter not included in resolved library elements ${microModuleToLibraryElements.keys}.',
        );
        return microModuleToLibraryElements[adapter]!;
      }).flattened;

      final Set<TypeNameAndUri> adapterSuperTypes = adapterLibraryElements
          .map((lib) => lib.classes.map((clazz) {
                final typeNamesAndUris = clazz.interfaces.map(_toTypeNameAndUri).followedBy(
                      clazz.allSupertypes.map(_toTypeNameAndUri),
                    );
                return typeNamesAndUris;
              }).flattenedToSet)
          .flattenedToSet;

      throwIf(
          adapterSuperTypes.containsAll(requiredInterfaces) == false,
          'There are required interfaces in port micro modules that have not been implemented by their corresponding '
          'adapters.\n\nMissing interfaces: ${(requiredInterfaces.difference(adapterSuperTypes)).map((interface) => interface).join(', ')}');
    }
  }

  static TypeNameAndUri _toTypeNameAndUri(InterfaceType type) => (type.toString(), type.element3.enclosingElement2.uri);
}
