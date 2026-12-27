import Foundation

/// IPP 2.0 wire constants (RFC 8010 / RFC 8011 + CUPS extensions).
public enum IppProtocol {
    public static let versionMajor: UInt8 = 2
    public static let versionMinor: UInt8 = 0
    public static let contentType = "application/ipp"

    //#region Operations
    public static let opPrintJob: UInt16 = 0x0002
    public static let opCancelJob: UInt16 = 0x0008
    public static let opGetJobAttributes: UInt16 = 0x0009
    public static let opGetPrinterAttributes: UInt16 = 0x000B
    public static let opCupsGetPrinters: UInt16 = 0x4002
    //#endregion

    //#region Delimiter tags
    public static let tagOperationAttributes: UInt8 = 0x01
    public static let tagJobAttributes: UInt8 = 0x02
    public static let tagEndOfAttributes: UInt8 = 0x03
    public static let tagPrinterAttributes: UInt8 = 0x04
    public static let tagUnsupportedAttributes: UInt8 = 0x05
    //#endregion

    //#region Value tags
    public static let tagUnsupported: UInt8 = 0x10
    public static let tagUnknown: UInt8 = 0x12
    public static let tagNoValue: UInt8 = 0x13
    public static let tagInteger: UInt8 = 0x21
    public static let tagBoolean: UInt8 = 0x22
    public static let tagEnum: UInt8 = 0x23
    public static let tagOctetString: UInt8 = 0x30
    public static let tagDateTime: UInt8 = 0x31
    public static let tagResolution: UInt8 = 0x32
    public static let tagRangeOfInteger: UInt8 = 0x33
    public static let tagBegCollection: UInt8 = 0x34
    public static let tagTextWithLanguage: UInt8 = 0x35
    public static let tagNameWithLanguage: UInt8 = 0x36
    public static let tagEndCollection: UInt8 = 0x37
    public static let tagTextWithoutLanguage: UInt8 = 0x41
    public static let tagNameWithoutLanguage: UInt8 = 0x42
    public static let tagKeyword: UInt8 = 0x44
    public static let tagURI: UInt8 = 0x45
    public static let tagURIScheme: UInt8 = 0x46
    public static let tagCharset: UInt8 = 0x47
    public static let tagNaturalLanguage: UInt8 = 0x48
    public static let tagMimeMediaType: UInt8 = 0x49
    public static let tagMemberAttrName: UInt8 = 0x4A
    //#endregion

    //#region Status codes
    public static let statusSuccessfulOK: UInt16 = 0x0000
    public static let statusClientErrorBadRequest: UInt16 = 0x0400
    public static let statusClientErrorNotFound: UInt16 = 0x0406
    public static let statusServerErrorOperationNotSupported: UInt16 = 0x0501

    public static func isSuccess(_ statusCode: UInt16) -> Bool {
        statusCode <= 0x00FF
    }
    //#endregion

    //#region Printer states
    public static let printerStateIdle: Int32 = 3
    public static let printerStateProcessing: Int32 = 4
    public static let printerStateStopped: Int32 = 5
    //#endregion
}
