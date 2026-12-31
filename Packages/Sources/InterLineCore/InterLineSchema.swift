import Foundation
import SwiftData

/// 固化现网 SQLite 结构为 V1 基线（Schema.Version(1, 0, 0)）：
/// 模型类名、字段名与默认值与既有无版本数据库保持 100% 一致，保证老用户覆盖升级无损识别为 V1。
/// 未来需要做非轻量级变更（字段重命名、拆表、修改唯一约束）时，先将本版模型冻结为命名空间嵌套类型，
/// 再新增 `InterLineSchemaV2` 并在 `InterLineMigrationPlan.stages` 中追加迁移步骤。
public enum InterLineSchemaV1: VersionedSchema {
    public static var versionIdentifier = Schema.Version(1, 0, 0)

    public static var models: [any PersistentModel.Type] {
        [Book.self, ReadingRecord.self, BookFolder.self]
    }
}

public enum InterLineMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] {
        [InterLineSchemaV1.self]
    }

    public static var stages: [MigrationStage] {
        []
    }
}

/// 统一的 SwiftData 容器工厂：App 生产入口与单元测试共享同一份版本化 Schema 与迁移计划。
public enum InterLineModelContainer {
    public static let currentSchema = Schema(versionedSchema: InterLineSchemaV1.self)

    public static func make(inMemory: Bool = false) throws -> ModelContainer {
        let config = ModelConfiguration(
            schema: currentSchema,
            isStoredInMemoryOnly: inMemory
        )
        return try ModelContainer(
            for: currentSchema,
            migrationPlan: InterLineMigrationPlan.self,
            configurations: [config]
        )
    }

    /// 打开指定路径的持久化数据库文件（供旧版无版本库 → V1 兼容性单测与迁移验证使用）。
    public static func make(url: URL) throws -> ModelContainer {
        let config = ModelConfiguration(
            schema: currentSchema,
            url: url
        )
        return try ModelContainer(
            for: currentSchema,
            migrationPlan: InterLineMigrationPlan.self,
            configurations: [config]
        )
    }
}
