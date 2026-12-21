import Foundation

/// Only the current user's processes. No process command lines or arguments.
enum AppEnergyReader {
    static func read(apps: [AppEnergy.Application]) async -> [pid_t: AppEnergy.Counter] {
        let uid = getuid()
        let filter = UInt32(PROC_UID_ONLY)
        let bytes = proc_listpids(filter, uid, nil, 0)
        guard bytes > 0 else { return [:] }
        let stride = MemoryLayout<pid_t>.stride
        var pids = [pid_t](repeating: 0, count: Int(bytes) / stride + 64)
        let used = pids.withUnsafeMutableBytes {
            proc_listpids(filter, uid, $0.baseAddress, Int32($0.count))
        }
        guard used > 0 else { return [:] }
        var parents: [pid_t: pid_t] = [:]
        for pid in pids.prefix(Int(used) / stride) where pid > 1 {
            if Task.isCancelled { return [:] }
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size,
                  info.pbsi_uid == uid else { continue }
            parents[pid] = pid_t(info.pbsi_ppid)
        }
        let roots = AppEnergy.roots(apps)
        let owners = AppEnergy.owners(parents: parents, roots: roots)
        let launches = Dictionary(apps.map { ($0.pid, $0.launched) }, uniquingKeysWith: { first, _ in first })
        var counters: [pid_t: AppEnergy.Counter] = [:]
        for (pid, owner) in owners where parents[pid] != nil {
            if Task.isCancelled { return [:] }
            var usage = rusage_info_v6()
            let result = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                }
            }
            guard result == 0 else { continue }
            counters[pid] = AppEnergy.Counter(app: owner, start: usage.ri_proc_start_abstime,
                                              nanojoules: usage.ri_energy_nj, ownerLaunch: launches[owner] ?? nil)
        }
        return counters
    }
}
