part of '../pocket_plugin.dart';

enum PocketPluginSchemaType {
  string,
  integer,
  number,
  boolean,
  nullValue,
  object,
  array,
  enumValue,
  reference,
  unknown,
}

/// A bounded serializable type node used by plugin descriptors.
///
/// Object properties which are absent from [required] are optional in the
/// generated TypeScript type.  References point to a name in the owning
/// [PocketPluginDescriptor.types] map.  No Dart code or raw TypeScript is
/// accepted by this model.
final class PocketPluginSchema {
  const PocketPluginSchema({
    required this.type,
    this.properties = const <String, PocketPluginSchema>{},
    this.required = const <String>{},
    this.items,
    this.enumValues = const <Object?>[],
    this.ref,
  });

  const PocketPluginSchema.string() : this(type: PocketPluginSchemaType.string);
  const PocketPluginSchema.integer()
    : this(type: PocketPluginSchemaType.integer);
  const PocketPluginSchema.number() : this(type: PocketPluginSchemaType.number);
  const PocketPluginSchema.boolean()
    : this(type: PocketPluginSchemaType.boolean);
  const PocketPluginSchema.nullValue()
    : this(type: PocketPluginSchemaType.nullValue);
  const PocketPluginSchema.unknown()
    : this(type: PocketPluginSchemaType.unknown);
  const PocketPluginSchema.array(PocketPluginSchema items)
    : this(type: PocketPluginSchemaType.array, items: items);
  const PocketPluginSchema.object({
    Map<String, PocketPluginSchema> properties =
        const <String, PocketPluginSchema>{},
    Set<String> required = const <String>{},
  }) : this(
         type: PocketPluginSchemaType.object,
         properties: properties,
         required: required,
       );
  const PocketPluginSchema.enumValue(List<Object?> values)
    : this(type: PocketPluginSchemaType.enumValue, enumValues: values);
  const PocketPluginSchema.reference(String name)
    : this(type: PocketPluginSchemaType.reference, ref: name);

  static const int maxDepth = 16;
  static const int maxNodes = 256;
  static const int maxProperties = 64;
  static const int maxEnumValues = 64;
  static const int maxStringLength = 256;

  final PocketPluginSchemaType type;
  final Map<String, PocketPluginSchema> properties;
  final Set<String> required;
  final PocketPluginSchema? items;
  final List<Object?> enumValues;
  final String? ref;

  Map<String, dynamic> toJson() {
    validate();
    return _toJsonUnchecked();
  }

  factory PocketPluginSchema.fromJson(Object? value) {
    final map = _schemaMap(value, 'schema');
    final rawType = map['type'];
    if (rawType == null && map['\$ref'] is String) {
      _rejectSchemaFields(map, const <String>{'\$ref'}, 'schema');
      return PocketPluginSchema.reference(map['\$ref'] as String)..validate();
    }
    if (rawType is! String) {
      throw const FormatException('plugin schema type must be a string');
    }
    final type = _schemaTypeFromWire(rawType);
    switch (type) {
      case PocketPluginSchemaType.object:
        _rejectSchemaFields(map, const <String>{
          'type',
          'properties',
          'required',
        }, 'schema');
        final rawProperties = map['properties'];
        final properties = <String, PocketPluginSchema>{};
        if (rawProperties != null) {
          final propertyMap = _schemaMap(rawProperties, 'schema.properties');
          for (final entry in propertyMap.entries) {
            properties[entry.key] = PocketPluginSchema.fromJson(entry.value);
          }
        }
        final rawRequired = map['required'];
        final required = <String>{};
        if (rawRequired != null) {
          if (rawRequired is! List) {
            throw const FormatException(
              'plugin schema required must be an array',
            );
          }
          for (final item in rawRequired) {
            if (item is! String) {
              throw const FormatException(
                'plugin schema required names must be strings',
              );
            }
            required.add(item);
          }
        }
        return PocketPluginSchema.object(
          properties: properties,
          required: required,
        )..validate();
      case PocketPluginSchemaType.array:
        _rejectSchemaFields(map, const <String>{'type', 'items'}, 'schema');
        return PocketPluginSchema.array(
          PocketPluginSchema.fromJson(map['items']),
        )..validate();
      case PocketPluginSchemaType.enumValue:
        _rejectSchemaFields(map, const <String>{'type', 'values'}, 'schema');
        final values = map['values'];
        if (values is! List) {
          throw const FormatException(
            'plugin enum schema values must be an array',
          );
        }
        return PocketPluginSchema.enumValue(List<Object?>.from(values))
          ..validate();
      case PocketPluginSchemaType.reference:
        _rejectSchemaFields(map, const <String>{'type', 'ref'}, 'schema');
        final name = map['ref'];
        if (name is! String) {
          throw const FormatException(
            'plugin reference schema ref must be a string',
          );
        }
        return PocketPluginSchema.reference(name)..validate();
      case PocketPluginSchemaType.string:
        _rejectSchemaFields(map, const <String>{'type'}, 'schema');
        return const PocketPluginSchema.string();
      case PocketPluginSchemaType.integer:
        _rejectSchemaFields(map, const <String>{'type'}, 'schema');
        return const PocketPluginSchema.integer();
      case PocketPluginSchemaType.number:
        _rejectSchemaFields(map, const <String>{'type'}, 'schema');
        return const PocketPluginSchema.number();
      case PocketPluginSchemaType.boolean:
        _rejectSchemaFields(map, const <String>{'type'}, 'schema');
        return const PocketPluginSchema.boolean();
      case PocketPluginSchemaType.nullValue:
        _rejectSchemaFields(map, const <String>{'type'}, 'schema');
        return const PocketPluginSchema.nullValue();
      case PocketPluginSchemaType.unknown:
        _rejectSchemaFields(map, const <String>{'type'}, 'schema');
        return const PocketPluginSchema.unknown();
    }
  }

  /// Validates the local schema grammar and resource bounds.  Descriptor
  /// validation additionally checks that every reference resolves.
  void validate() {
    final state = _SchemaValidationState();
    _validateSchema(this, state, 'schema');
  }

  Map<String, dynamic> _toJsonUnchecked() {
    switch (type) {
      case PocketPluginSchemaType.object:
        return <String, dynamic>{
          'type': 'object',
          if (properties.isNotEmpty)
            'properties': <String, dynamic>{
              for (final key in properties.keys.toList()..sort())
                key: properties[key]!._toJsonUnchecked(),
            },
          if (required.isNotEmpty) 'required': required.toList()..sort(),
        };
      case PocketPluginSchemaType.array:
        return <String, dynamic>{
          'type': 'array',
          'items': items!._toJsonUnchecked(),
        };
      case PocketPluginSchemaType.enumValue:
        return <String, dynamic>{'type': 'enum', 'values': enumValues};
      case PocketPluginSchemaType.reference:
        return <String, dynamic>{'type': 'ref', 'ref': ref};
      case PocketPluginSchemaType.string:
        return <String, dynamic>{'type': 'string'};
      case PocketPluginSchemaType.integer:
        return <String, dynamic>{'type': 'integer'};
      case PocketPluginSchemaType.number:
        return <String, dynamic>{'type': 'number'};
      case PocketPluginSchemaType.boolean:
        return <String, dynamic>{'type': 'boolean'};
      case PocketPluginSchemaType.nullValue:
        return <String, dynamic>{'type': 'null'};
      case PocketPluginSchemaType.unknown:
        return <String, dynamic>{'type': 'unknown'};
    }
  }
}

Map<String, dynamic> _schemaMap(Object? value, String field) {
  if (value is! Map) throw FormatException('$field must be an object');
  final result = <String, dynamic>{};
  for (final entry in value.entries) {
    if (entry.key is! String) {
      throw FormatException('$field keys must be strings');
    }
    result[entry.key as String] = entry.value;
  }
  return result;
}

PocketPluginSchemaType _schemaTypeFromWire(String value) {
  switch (value) {
    case 'string':
      return PocketPluginSchemaType.string;
    case 'integer':
      return PocketPluginSchemaType.integer;
    case 'number':
      return PocketPluginSchemaType.number;
    case 'boolean':
      return PocketPluginSchemaType.boolean;
    case 'null':
      return PocketPluginSchemaType.nullValue;
    case 'object':
      return PocketPluginSchemaType.object;
    case 'array':
      return PocketPluginSchemaType.array;
    case 'enum':
      return PocketPluginSchemaType.enumValue;
    case 'ref':
      return PocketPluginSchemaType.reference;
    case 'unknown':
      return PocketPluginSchemaType.unknown;
    default:
      throw FormatException('unsupported plugin schema type: $value');
  }
}

void _rejectSchemaFields(
  Map<String, dynamic> map,
  Set<String> allowed,
  String field,
) {
  final unknown = map.keys.where((key) => !allowed.contains(key)).toList()
    ..sort();
  if (unknown.isNotEmpty) {
    throw FormatException('$field has unknown fields: ${unknown.join(', ')}');
  }
}

final class _SchemaValidationState {
  int nodes = 0;
}

void _validateSchema(
  PocketPluginSchema schema,
  _SchemaValidationState state,
  String path, [
  int depth = 0,
]) {
  if (depth > PocketPluginSchema.maxDepth) {
    throw ArgumentError(
      '$path exceeds schema depth ${PocketPluginSchema.maxDepth}',
    );
  }
  state.nodes++;
  if (state.nodes > PocketPluginSchema.maxNodes) {
    throw ArgumentError(
      'plugin schema exceeds ${PocketPluginSchema.maxNodes} nodes',
    );
  }
  switch (schema.type) {
    case PocketPluginSchemaType.object:
      if (schema.properties.length > PocketPluginSchema.maxProperties) {
        throw ArgumentError(
          '$path exceeds ${PocketPluginSchema.maxProperties} properties',
        );
      }
      if (schema.items != null ||
          schema.enumValues.isNotEmpty ||
          schema.ref != null) {
        throw ArgumentError('$path object schema has incompatible fields');
      }
      for (final entry in schema.properties.entries) {
        if (entry.key.isEmpty ||
            entry.key.length > PocketPluginSchema.maxStringLength ||
            entry.key.contains('\u0000')) {
          throw ArgumentError('$path has an invalid property name');
        }
        _validateSchema(
          entry.value,
          state,
          '$path.properties.${entry.key}',
          depth + 1,
        );
      }
      if (!schema.properties.keys.toSet().containsAll(schema.required)) {
        throw ArgumentError('$path.required contains an undeclared property');
      }
      break;
    case PocketPluginSchemaType.array:
      if (schema.items == null ||
          schema.properties.isNotEmpty ||
          schema.required.isNotEmpty ||
          schema.enumValues.isNotEmpty ||
          schema.ref != null) {
        throw ArgumentError('$path array schema has incompatible fields');
      }
      _validateSchema(schema.items!, state, '$path.items', depth + 1);
      break;
    case PocketPluginSchemaType.enumValue:
      if (schema.enumValues.isEmpty ||
          schema.enumValues.length > PocketPluginSchema.maxEnumValues ||
          schema.properties.isNotEmpty ||
          schema.required.isNotEmpty ||
          schema.items != null ||
          schema.ref != null) {
        throw ArgumentError('$path enum schema is invalid');
      }
      for (final value in schema.enumValues) {
        if (value is! String &&
            value is! num &&
            value is! bool &&
            value != null) {
          throw ArgumentError('$path enum values must be JSON primitives');
        }
        if (value is double && !value.isFinite) {
          throw ArgumentError('$path enum values must be finite');
        }
        if (value is String &&
            value.length > PocketPluginSchema.maxStringLength) {
          throw ArgumentError('$path enum string is too long');
        }
      }
      break;
    case PocketPluginSchemaType.reference:
      if (schema.ref == null ||
          !RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,63}$').hasMatch(schema.ref!) ||
          schema.properties.isNotEmpty ||
          schema.required.isNotEmpty ||
          schema.items != null ||
          schema.enumValues.isNotEmpty) {
        throw ArgumentError('$path reference schema is invalid');
      }
      break;
    case PocketPluginSchemaType.string:
    case PocketPluginSchemaType.integer:
    case PocketPluginSchemaType.number:
    case PocketPluginSchemaType.boolean:
    case PocketPluginSchemaType.nullValue:
    case PocketPluginSchemaType.unknown:
      if (schema.properties.isNotEmpty ||
          schema.required.isNotEmpty ||
          schema.items != null ||
          schema.enumValues.isNotEmpty ||
          schema.ref != null) {
        throw ArgumentError('$path primitive schema has incompatible fields');
      }
  }
}

void _collectSchemaReferences(
  PocketPluginSchema schema,
  Set<String> references,
) {
  switch (schema.type) {
    case PocketPluginSchemaType.reference:
      references.add(schema.ref!);
    case PocketPluginSchemaType.object:
      for (final child in schema.properties.values) {
        _collectSchemaReferences(child, references);
      }
    case PocketPluginSchemaType.array:
      _collectSchemaReferences(schema.items!, references);
    case PocketPluginSchemaType.string:
    case PocketPluginSchemaType.integer:
    case PocketPluginSchemaType.number:
    case PocketPluginSchemaType.boolean:
    case PocketPluginSchemaType.nullValue:
    case PocketPluginSchemaType.enumValue:
    case PocketPluginSchemaType.unknown:
      break;
  }
}

/// Schemas for one capability's request parameters, request result, or
/// stream item.  Existing descriptors may omit this object entirely.
final class PocketPluginCapabilitySchema {
  const PocketPluginCapabilitySchema({
    this.parameters,
    this.result,
    this.streamItem,
  });

  final PocketPluginSchema? parameters;
  final PocketPluginSchema? result;
  final PocketPluginSchema? streamItem;

  bool get isEmpty =>
      parameters == null && result == null && streamItem == null;

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (parameters != null) 'parameters': parameters!.toJson(),
    if (result != null) 'result': result!.toJson(),
    if (streamItem != null) 'streamItem': streamItem!.toJson(),
  };

  factory PocketPluginCapabilitySchema.fromJson(Object? value) {
    final map = _schemaMap(value, 'capability.schema');
    final allowed = const <String>{'parameters', 'result', 'streamItem'};
    final unknown = map.keys.where((key) => !allowed.contains(key));
    if (unknown.isNotEmpty) {
      throw FormatException(
        'unknown capability schema fields: ${unknown.join(', ')}',
      );
    }
    return PocketPluginCapabilitySchema(
      parameters: map.containsKey('parameters')
          ? PocketPluginSchema.fromJson(map['parameters'])
          : null,
      result: map.containsKey('result')
          ? PocketPluginSchema.fromJson(map['result'])
          : null,
      streamItem: map.containsKey('streamItem')
          ? PocketPluginSchema.fromJson(map['streamItem'])
          : null,
    );
  }
}
