import Foundation
import RivetCore

extension DurableTaskStore {
    func deduplicateSteps(_ steps: [AgentTaskStepReceipt]) -> [AgentTaskStepReceipt] {
        var byKey: [String: AgentTaskStepReceipt] = [:]
        var orderedKeys: [String] = []
        for step in steps {
            if let existing = byKey[step.idempotencyKey] {
                if existing.status != .verified && step.status == .verified {
                    byKey[step.idempotencyKey] = step
                }
            } else {
                byKey[step.idempotencyKey] = step
                orderedKeys.append(step.idempotencyKey)
            }
        }
        return orderedKeys
            .compactMap { byKey[$0] }
            .sorted { lhs, rhs in
                if lhs.stepIndex != rhs.stepIndex {
                    return lhs.stepIndex < rhs.stepIndex
                }
                return lhs.idempotencyKey < rhs.idempotencyKey
            }
    }

    func ensureTasksDirectory() throws {
        do {
            try FileManager.default.createDirectory(
                at: tasksDirectoryURL,
                withIntermediateDirectories: true
            )
        } catch {
            throw RivetAgentError.taskPersistenceFailed(
                path: tasksDirectoryURL.path,
                reason: error.localizedDescription
            )
        }
    }

    func writeTaskToDisk(_ task: DurableAgentTask) throws {
        let fileURL = try taskFileURL(for: task.id)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(task)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            throw RivetAgentError.taskPersistenceFailed(
                path: fileURL.path,
                reason: error.localizedDescription
            )
        }
    }

    func readTaskFromDisk(at url: URL) throws -> DurableAgentTask {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(DurableAgentTask.self, from: data)
        } catch {
            throw RivetAgentError.taskPersistenceFailed(
                path: url.path,
                reason: error.localizedDescription
            )
        }
    }

    func currentTimestamp() -> Date {
        Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    }
}
