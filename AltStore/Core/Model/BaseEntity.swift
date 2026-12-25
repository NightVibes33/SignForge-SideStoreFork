//
//  BaseEntity.swift
//  AltStore
//
//  Created by Magesh K on 28/01/25.
//  Copyright © 2025 SideStore. All rights reserved.
//

import CoreData

@objc public enum SerializationFormat: Int {
    case json
    case plist
}

public class BaseEntity: NSManagedObject, Fetchable
{
    @nonobjc class func fetchRequest<T>() -> NSFetchRequest<T>
    {
        fatalError("method not implemented, subclass needs to provide an implementation")
    }

    internal override init(entity: NSEntityDescription, insertInto context: NSManagedObjectContext?)
    {
        super.init(entity: entity, insertInto: context)
        
//        debugLog("\(BaseEntity.self):\(type(of: self)): Inserting: \(entity.name ?? "nil") into context: \(String(describing: context))")
    }
    
    @objc(serializeWithFormat:)
    public func serialize(format: SerializationFormat) -> Data? {
        verboseLog("[BaseEntity] serialize(format: \(format)) started for \(self.entity.name ?? "Entity")")
        let dict = self.serializeToDictionary(format: format)
        
        switch format {
        case .json:
            return try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
        case .plist:
            return try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        }
    }
    
    @objc(serializeToStringWithFormat:)
    public func serializeToString(format: SerializationFormat) -> String? {
        guard let data = self.serialize(format: format) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    
    @objc(deserializeFromData:format:context:)
    public class func deserialize(from data: Data, format: SerializationFormat, context: NSManagedObjectContext) -> BaseEntity? {
        verboseLog("[BaseEntity] deserialize(from:format: \(format)) started for \(self.entity().name ?? "Entity")")
        let parsedDict: [String: Any]?
        switch format {
        case .json:
            parsedDict = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
        case .plist:
            parsedDict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
        }
        
        guard let dict = parsedDict else {
            debugLog("[BaseEntity] deserialize failed: unable to parse data to dictionary for \(self.entity().name ?? "Entity")")
            return nil
        }
        guard self.validArchive(dict, entity: self.entity()) else { return nil }
        return self.restore(from: dict, context: context)
    }
    
    @objc(deserializeFromString:format:context:)
    public class func deserialize(from string: String, format: SerializationFormat, context: NSManagedObjectContext) -> BaseEntity? {
        guard let data = string.data(using: .utf8) else { return nil }
        return self.deserialize(from: data, format: format, context: context)
    }
    
    // Internal helper that serializes to a raw dictionary
    private func serializeToDictionary(format: SerializationFormat) -> [String: Any] {
        verboseLog("[BaseEntity] serializeToDictionary started for \(self.entity.name ?? "Entity")")
        var dictionary = [String: Any]()
        
        // 1. Serialize primitive attributes
        for (name, attribute) in self.entity.attributesByName {
            guard !attribute.isTransient else { continue }
            if let value = self.value(forKey: name) {
                dictionary[name] = Self.encodeAttribute(value, attribute: attribute, format: format)
            }
        }
        
        // 2. Traverse and serialize relationships
        for (name, relationship) in self.entity.relationshipsByName {
            guard !relationship.isTransient else { continue }
            
            // Avoid loop: Skip inverse relationship if the parent owns us via Cascade delete rule
            if let inverse = relationship.inverseRelationship, inverse.deleteRule == .cascadeDeleteRule {
                verboseLog("[BaseEntity] Skipping inverse relationship loop: \(name) for \(self.entity.name ?? "Entity")")
                continue
            }
            
            if let value = self.value(forKey: name) {
                if relationship.isToMany {
                    // An ordered Core Data relationship is NSOrderedSet, not Set.
                    let children = relationship.isOrdered
                        ? (value as? NSOrderedSet)?.array
                        : (value as? NSSet)?.allObjects
                    if let children {
                        dictionary[name] = children.compactMap { child -> [String: Any]? in
                            guard let child = child as? BaseEntity else { return nil }
                            return relationship.deleteRule == .cascadeDeleteRule
                                ? child.serializeToDictionary(format: format)
                                : child.referenceKeysRepresentation(format: format)
                        }
                    }
                } else {
                    if let object = value as? NSManagedObject {
                        if relationship.deleteRule == .cascadeDeleteRule {
                            // Composition (Owned): Serialize recursively by value
                            verboseLog("[BaseEntity] Serializing composition to-one relationship recursively: \(name)")
                            dictionary[name] = (object as? BaseEntity)?.serializeToDictionary(format: format)
                        } else {
                            // Association (Referenced): Serialize only lookup keys
                            verboseLog("[BaseEntity] Serializing association to-one relationship keys: \(name)")
                            dictionary[name] = (object as? BaseEntity)?.referenceKeysRepresentation(format: format)
                        }
                    }
                }
            }
        }
        
        verboseLog("[BaseEntity] serializeToDictionary completed for \(self.entity.name ?? "Entity")")
        return dictionary
    }
    
    // Helper to generate the minimum lookup key(s) for a referenced entity
    private func referenceKeysRepresentation(format: SerializationFormat) -> [String: Any] {
        for names in Self.identityGroups(in: self.entity) {
            var keys = [String: Any]()
            for name in names {
                guard let attribute = self.entity.attributesByName[name],
                      let value = self.value(forKey: name) else { continue }
                keys[name] = Self.encodeAttribute(value, attribute: attribute, format: format)
            }
            if !keys.isEmpty, names.allSatisfy({ keys[$0] != nil || self.entity.attributesByName[$0]?.isOptional == true }) {
                return keys
            }
        }
        return [:]
    }

    // Use a complete uniqueness constraint, never just one field of a composite key.
    private static func identityGroups(in entity: NSEntityDescription) -> [[String]] {
        let constraints = entity.uniquenessConstraints.compactMap { $0 as? [String] }.filter { !$0.isEmpty }
        if !constraints.isEmpty { return constraints }
        return ["identifier", "bundleIdentifier"].filter { entity.attributesByName[$0] != nil }.map { [$0] }
    }

    private static func encodeAttribute(_ value: Any, attribute: NSAttributeDescription, format: SerializationFormat) -> Any {
        switch attribute.attributeType {
        case .URIAttributeType:
            if let url = value as? URL { return url.absoluteString }
        case .dateAttributeType:
            if format == .json, let date = value as? Date { return ["$date": date.timeIntervalSince1970] }
        case .UUIDAttributeType:
            if let uuid = value as? UUID { return uuid.uuidString }
        case .binaryDataAttributeType:
            if format == .json, let data = value as? Data { return ["$data": data.base64EncodedString()] }
        default: break
        }
        return value
    }

    // Decode markers only for their declared attribute type (a transformable dictionary may
    // legitimately contain "$date"), and reject invalid scalar values before calling KVC.
    private static func attributeValue(_ raw: Any, for attribute: NSAttributeDescription) -> Any? {
        switch attribute.attributeType {
        case .dateAttributeType:
            if let date = raw as? Date { return date }
            guard let dict = raw as? [String: Any], dict.count == 1,
                  let value = dict["$date"] as? NSNumber, value.doubleValue.isFinite else { return nil }
            return Date(timeIntervalSince1970: value.doubleValue)
        case .URIAttributeType:
            if let url = raw as? URL { return url }
            guard let string = raw as? String, !string.isEmpty else { return nil }
            return URL(string: string)
        case .UUIDAttributeType:
            if let uuid = raw as? UUID { return uuid }
            return (raw as? String).flatMap { UUID(uuidString: $0) }
        case .binaryDataAttributeType:
            if let data = raw as? Data { return data }
            guard let dict = raw as? [String: String], dict.count == 1, let value = dict["$data"] else { return nil }
            return Data(base64Encoded: value)
        case .stringAttributeType: return raw as? String
        case .integer16AttributeType, .integer32AttributeType, .integer64AttributeType:
            guard let number = raw as? NSNumber else { return nil }
            let integer = number.int64Value
            guard number.compare(NSNumber(value: integer)) == .orderedSame else { return nil }
            if attribute.attributeType == .integer16AttributeType && Int16(exactly: integer) == nil { return nil }
            if attribute.attributeType == .integer32AttributeType && Int32(exactly: integer) == nil { return nil }
            return NSNumber(value: integer)
        case .booleanAttributeType:
            guard let number = raw as? NSNumber, number == 0 || number == 1 else { return nil }
            return NSNumber(value: number.boolValue)
        case .floatAttributeType, .doubleAttributeType:
            guard let number = raw as? NSNumber, number.doubleValue.isFinite,
                  attribute.attributeType != .floatAttributeType || number.floatValue.isFinite else { return nil }
            return number
        case .decimalAttributeType:
            guard let number = raw as? NSNumber, number.doubleValue.isFinite else { return nil }
            return NSDecimalNumber(decimal: number.decimalValue)
        case .transformableAttributeType: return raw is NSNull ? nil : raw
        default: return nil
        }
    }

    // Validate the full owned graph before touching the context. A malformed child must
    // not erase or reorder the rest of an existing relationship during restoration.
    private static func validArchive(_ dictionary: [String: Any], entity: NSEntityDescription) -> Bool {
        for (name, attribute) in entity.attributesByName where !attribute.isTransient {
            guard let raw = dictionary[name] else { continue }
            if raw is NSNull {
                if !attribute.isOptional { return false }
            } else if attributeValue(raw, for: attribute) == nil { return false }
        }
        for (name, relationship) in entity.relationshipsByName where !relationship.isTransient {
            guard relationship.inverseRelationship?.deleteRule != .cascadeDeleteRule,
                  let raw = dictionary[name], let dest = relationship.destinationEntity else { continue }
            let children: [[String: Any]]
            if relationship.isToMany {
                guard let array = raw as? [[String: Any]] else { return false }
                children = array
            } else {
                guard let child = raw as? [String: Any] else { return false }
                children = [child]
            }
            if relationship.deleteRule == .cascadeDeleteRule &&
                !children.allSatisfy({ validArchive($0, entity: dest) }) { return false }
        }
        return true
    }

    // Internal helper that restores from a raw dictionary
    internal class func restore(from dictionary: [String: Any], context: NSManagedObjectContext) -> BaseEntity? {
        let entityDesc = self.entity()
        guard let entityName = entityDesc.name else { return nil }
        verboseLog("[BaseEntity] restore(from:context:) started for \(entityName)")
        
        var attributes = [String: Any]()
        for (name, attribute) in entityDesc.attributesByName where !attribute.isTransient {
            guard let raw = dictionary[name] else { continue }
            if raw is NSNull, attribute.isOptional { attributes[name] = NSNull(); continue }
            guard let value = self.attributeValue(raw, for: attribute) else { return nil }
            attributes[name] = value
        }

        let object: BaseEntity
        let hasSchemaConstraints = !entityDesc.uniquenessConstraints.isEmpty
        if hasSchemaConstraints, let existing = self.fetchExisting(matching: dictionary, context: context) {
            debugLog("[BaseEntity] restore: found existing \(entityName) by identity. Reusing in-place.")
            object = existing
        } else {
            debugLog("[BaseEntity] restore: no existing \(entityName) found by identity. Inserting new object.")
            object = NSEntityDescription.insertNewObject(forEntityName: entityName, into: context) as! BaseEntity
        }
        
        // Populate attributes
        for (name, value) in attributes {
            object.setValue(value is NSNull ? nil : value, forKey: name)
        }

        // Owned objects must exist before same-parent references (e.g. featuredApps) are resolved.
        let relationships = entityDesc.relationshipsByName.sorted {
            ($0.value.deleteRule == .cascadeDeleteRule ? 0 : 1, $0.key) <
                ($1.value.deleteRule == .cascadeDeleteRule ? 0 : 1, $1.key)
        }
        for (name, relationship) in relationships {
            guard !relationship.isTransient else { continue }
            
            // Skip inverse relationship back to the parent to prevent loops
            if let inverse = relationship.inverseRelationship, inverse.deleteRule == .cascadeDeleteRule {
                verboseLog("[BaseEntity] restore: skipping inverse relationship \(name) to prevent loops")
                continue
            }
            
            guard let relationData = dictionary[name] else { continue }
            
            guard let destClassName = relationship.destinationEntity?.managedObjectClassName,
                  let destinationClass = NSClassFromString(destClassName) as? BaseEntity.Type else {
                continue
            }
            
            if relationship.isToMany {
                if let array = relationData as? [[String: Any]] {
                    verboseLog("[BaseEntity] restore: processing to-many relationship \(name) for \(entityName) with \(array.count) items")
                    var childObjects = [NSManagedObject]()
                    for childDict in array {
                        if relationship.deleteRule == .cascadeDeleteRule {
                            // Composition: Restore child recursively
                            if let child = destinationClass.restore(from: childDict, context: context) {
                                childObjects.append(child)
                            }
                        } else {
                            // Association: Match existing child by keys
                            if let child = destinationClass.fetchExisting(matching: childDict, context: context) {
                                childObjects.append(child)
                            } else {
                                verboseLog("[BaseEntity] restore: association child for to-many relationship \(name) not found matching \(childDict)")
                            }
                        }
                    }
                    // Core Data maintains inverse relationships when the forward value is assigned.
                    if relationship.isOrdered {
                        object.setValue(NSOrderedSet(array: childObjects), forKey: name)
                    } else {
                        object.setValue(NSSet(array: childObjects), forKey: name)
                    }
                }
            } else {
                if let childDict = relationData as? [String: Any] {
                    verboseLog("[BaseEntity] restore: processing to-one relationship \(name) for \(entityName)")
                    if relationship.deleteRule == .cascadeDeleteRule {
                        // Composition: Restore child recursively
                        if let child = destinationClass.restore(from: childDict, context: context) {
                            object.setValue(child, forKey: name)
                        }
                    } else {
                        // Association: Match existing child by keys
                        if let child = destinationClass.fetchExisting(matching: childDict, context: context) {
                            object.setValue(child, forKey: name)
                        } else {
                            verboseLog("[BaseEntity] restore: association child for to-one relationship \(name) not found matching \(childDict)")
                        }
                    }
                }
            }
        }
        
        verboseLog("[BaseEntity] restore completed successfully for \(entityName)")
        return object
    }
    
    private class func fetchExisting(matching keys: [String: Any], context: NSManagedObjectContext) -> BaseEntity? {
        let entity = self.entity()
        guard let name = entity.name else { return nil }
        for group in self.identityGroups(in: entity) {
            var predicates = [NSPredicate]()
            var hasNonNilValue = false
            for key in group {
                guard let attribute = entity.attributesByName[key] else { break }
                if let raw = keys[key], !(raw is NSNull) {
                    guard let value = self.attributeValue(raw, for: attribute) else { break }
                    predicates.append(NSPredicate(format: "%K == %@", argumentArray: [key, value]))
                    hasNonNilValue = true
                } else if attribute.isOptional {
                    // Omitted optional identity components represent nil, not a wildcard.
                    predicates.append(NSPredicate(format: "%K == nil", key))
                } else { break }
            }
            guard predicates.count == group.count, hasNonNilValue else { continue }
            let request = NSFetchRequest<BaseEntity>(entityName: name)
            request.fetchLimit = 2
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
            guard let result = try? context.fetch(request), result.count == 1 else { continue }
            return result[0]
        }
        return nil
    }
}
