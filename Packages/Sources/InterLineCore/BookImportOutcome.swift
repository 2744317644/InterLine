import Foundation

/// 本地导入管线的统一结果：新增入库、修复已存在文件或判定已在书库。
public enum BookImportOutcome {
    case imported(Book)
    case repaired(Book)
    case alreadyInLibrary(Book)
}
