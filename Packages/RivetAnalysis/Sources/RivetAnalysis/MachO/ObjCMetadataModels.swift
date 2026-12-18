import Foundation

/// Parsed Objective-C method record from classic or 12-byte relative `method_list_t`.
public struct ObjCMethodInfo: Codable, Hashable, Sendable {
    public let name: String
    public let typeEncoding: String
    public let implementationAddress: UInt64
    public let isClassMethod: Bool

    public init(
        name: String,
        typeEncoding: String,
        implementationAddress: UInt64,
        isClassMethod: Bool
    ) {
        self.name = name
        self.typeEncoding = typeEncoding
        self.implementationAddress = implementationAddress
        self.isClassMethod = isClassMethod
    }
}

/// Parsed Objective-C instance variable record from `ivar_list_t`.
public struct ObjCIvarInfo: Codable, Hashable, Sendable {
    public let name: String
    public let typeEncoding: String
    public let offset: UInt32?
    public let size: UInt32

    public init(name: String, typeEncoding: String, offset: UInt32?, size: UInt32) {
        self.name = name
        self.typeEncoding = typeEncoding
        self.offset = offset
        self.size = size
    }
}

/// Parsed Objective-C property record from `property_list_t`.
public struct ObjCPropertyInfo: Codable, Hashable, Sendable {
    public let name: String
    public let attributes: String

    public init(name: String, attributes: String) {
        self.name = name
        self.attributes = attributes
    }
}

/// Parsed Objective-C class descriptor from `__objc_classlist`.
public struct ObjCClassInfo: Codable, Hashable, Sendable {
    public let name: String
    public let superclassName: String?
    public let isSwiftClass: Bool
    public let vmAddress: UInt64
    public let protocols: [String]
    public let ivars: [ObjCIvarInfo]
    public let properties: [ObjCPropertyInfo]
    public let instanceMethods: [ObjCMethodInfo]
    public let classMethods: [ObjCMethodInfo]

    public init(
        name: String,
        superclassName: String?,
        isSwiftClass: Bool,
        vmAddress: UInt64,
        protocols: [String],
        ivars: [ObjCIvarInfo],
        properties: [ObjCPropertyInfo],
        instanceMethods: [ObjCMethodInfo],
        classMethods: [ObjCMethodInfo]
    ) {
        self.name = name
        self.superclassName = superclassName
        self.isSwiftClass = isSwiftClass
        self.vmAddress = vmAddress
        self.protocols = protocols
        self.ivars = ivars
        self.properties = properties
        self.instanceMethods = instanceMethods
        self.classMethods = classMethods
    }
}

/// Parsed Objective-C protocol descriptor from `__objc_protolist`.
public struct ObjCProtocolInfo: Codable, Hashable, Sendable {
    public let name: String
    public let vmAddress: UInt64
    public let adoptedProtocols: [String]
    public let instanceMethods: [ObjCMethodInfo]
    public let classMethods: [ObjCMethodInfo]
    public let optionalInstanceMethods: [ObjCMethodInfo]
    public let optionalClassMethods: [ObjCMethodInfo]
    public let properties: [ObjCPropertyInfo]

    public init(
        name: String,
        vmAddress: UInt64,
        adoptedProtocols: [String],
        instanceMethods: [ObjCMethodInfo],
        classMethods: [ObjCMethodInfo],
        optionalInstanceMethods: [ObjCMethodInfo],
        optionalClassMethods: [ObjCMethodInfo],
        properties: [ObjCPropertyInfo]
    ) {
        self.name = name
        self.vmAddress = vmAddress
        self.adoptedProtocols = adoptedProtocols
        self.instanceMethods = instanceMethods
        self.classMethods = classMethods
        self.optionalInstanceMethods = optionalInstanceMethods
        self.optionalClassMethods = optionalClassMethods
        self.properties = properties
    }
}

/// Parsed Objective-C category descriptor from `__objc_catlist`.
public struct ObjCCategoryInfo: Codable, Hashable, Sendable {
    public let name: String
    public let className: String?
    public let vmAddress: UInt64
    public let protocols: [String]
    public let instanceMethods: [ObjCMethodInfo]
    public let classMethods: [ObjCMethodInfo]
    public let properties: [ObjCPropertyInfo]

    public init(
        name: String,
        className: String?,
        vmAddress: UInt64,
        protocols: [String],
        instanceMethods: [ObjCMethodInfo],
        classMethods: [ObjCMethodInfo],
        properties: [ObjCPropertyInfo]
    ) {
        self.name = name
        self.className = className
        self.vmAddress = vmAddress
        self.protocols = protocols
        self.instanceMethods = instanceMethods
        self.classMethods = classMethods
        self.properties = properties
    }
}

/// Complete decoded Objective-C metadata extracted from a 64-bit Mach-O slice.
public struct ObjCMetadataDump: Codable, Hashable, Sendable {
    public let classes: [ObjCClassInfo]
    public let protocols: [ObjCProtocolInfo]
    public let categories: [ObjCCategoryInfo]

    public static let empty = ObjCMetadataDump(classes: [], protocols: [], categories: [])

    public var isEmpty: Bool {
        classes.isEmpty && protocols.isEmpty && categories.isEmpty
    }

    public init(
        classes: [ObjCClassInfo],
        protocols: [ObjCProtocolInfo],
        categories: [ObjCCategoryInfo]
    ) {
        self.classes = classes
        self.protocols = protocols
        self.categories = categories
    }
}
