// Local SQLite microbenchmarks for check_performance.sh. Each sample reopens the store.
// The OS file cache stays warm. No SwiftUI, network, CloudKit or real library data.
import CoreData
import Foundation
import OSLog

@objc(ListItem) final class ListItem: NSManagedObject {
    @NSManaged var tvShow: TVShow?
    var media: TVShow? { tvShow }
}

@objc(TVShow) final class TVShow: NSManagedObject {
    @NSManaged var id: String
    @NSManaged var networkSet: NSSet?
}

let base = URL(fileURLWithPath: CommandLine.arguments[1])
let model = NSManagedObjectModel(contentsOf: base.appendingPathComponent("Model.mom"))!
for entity in model.entities {
    let name = entity.name!
    entity.managedObjectClassName = ["TVShow", "ListItem"].contains(name) ? name : "NSManagedObject"
}

func openStore() -> NSPersistentContainer {
    let container = NSPersistentContainer(name: "Bench", managedObjectModel: model)
    let description = NSPersistentStoreDescription(url: base.appendingPathComponent("Bench.sqlite"))
    description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
    container.persistentStoreDescriptions = [description]
    container.loadPersistentStores { _, error in precondition(error == nil, String(describing: error)) }
    return container
}

let count = 1_000
autoreleasepool {
    let container = openStore()
    let context = container.viewContext
    func insert(_ name: String) -> NSManagedObject {
        NSEntityDescription.insertNewObject(forEntityName: name, into: context)
    }
    let list = insert("MediaList")
    for i in 0..<count {
        let item = insert("ListItem") as! ListItem
        item.setValue(list, forKey: "list")
        item.setValue(i, forKey: "order")
        let show = insert("TVShow") as! TVShow
        item.tvShow = show
        show.id = String(i)
        show.networkSet = NSSet(array: (0..<6).map { j in
            let network = insert("Network")
            network.setValue(j, forKey: "id")
            return network
        })
    }
    try! context.save()
}

func milliseconds(_ work: () -> Void) -> Double {
    let start = ProcessInfo.processInfo.systemUptime
    work()
    return (ProcessInfo.processInfo.systemUptime - start) * 1_000
}

func sample(baseline: Bool) -> (read: Double, match: Double) {
    let container = openStore()
    let context = container.viewContext
    var rows = [ListItem]()
    let read = milliseconds {
        let request = NSFetchRequest<ListItem>(entityName: "ListItem")
        request.predicate = NSPredicate(format: "tvShow != nil AND list != nil")
        request.sortDescriptors = [
            NSSortDescriptor(key: "order", ascending: true),
            NSSortDescriptor(key: "addedAtRaw", ascending: true)
        ]
        request.relationshipKeyPathsForPrefetching = baseline ? ["tvShow", "tvShow.networkSet"] : ["tvShow"]
        rows = try! context.fetch(request)
        precondition(Set(rows.compactMap { $0.media?.id }).count == count)
        for row in rows.prefix(10) {
            let networks = row.tvShow!.networkSet! as! Set<NSManagedObject>
            precondition(Set(networks.map { $0.value(forKey: "id") as! Int }) == Set(0..<6))
        }
    }
    let match = milliseconds {
        if baseline {
            for id in 0..<count {
                precondition(rows.first { $0.tvShow?.id == String(id) } === rows[id])
            }
        } else {
            let index = indexByID(rows)
            for id in 0..<count { precondition(index[String(id)] === rows[id]) }
        }
    }
    let duplicate = ListItem(context: context)
    duplicate.tvShow = rows[0].tvShow
    precondition(indexByID(rows + [duplicate])["0"] === rows[0])
    precondition(indexByID(Array(rows.dropFirst()))["0"] == nil)
    return (read, match)
}

// Alternate order to limit warm-up bias. Check correctness above and report timings
// separately so machine load can't turn a correct run into a flaky failure.
var samples = [Bool: [(read: Double, match: Double)]]()
for run in 0..<7 {
    for baseline in run.isMultiple(of: 2) ? [true, false] : [false, true] {
        samples[baseline, default: []].append(autoreleasepool { sample(baseline: baseline) })
    }
}
for baseline in [true, false] {
    let runs = samples[baseline]!
    NSLog("1,000 shows (%@) median read %.2f ms, refresh matching %.2f ms",
          baseline ? "all providers, linear search" : "visible providers, ID index",
          runs.map(\.read).sorted()[3], runs.map(\.match).sorted()[3])
}

// Opening a second window or accepting a share can happen immediately after launch.
// Both stores must be usable as soon as the loader returns, regardless of callback order.
for asynchronous in [false, true] {
    let container = NSPersistentCloudKitContainer(name: "Startup", managedObjectModel: model)
    let urls = ["private", "shared"].map { base.appendingPathComponent("\($0)-\(asynchronous).sqlite") }
    container.persistentStoreDescriptions = urls.map { url in
        let description = NSPersistentStoreDescription(url: url)
        description.shouldAddStoreAsynchronously = asynchronous
        return description
    }
    let error = await StoreLoader.loadStores(container: container, logger: Logger())
    precondition(error == nil, String(describing: error))
    for url in urls {
        precondition(container.persistentStoreCoordinator.persistentStore(for: url) != nil)
    }
}
NSLog("Both startup stores ready with synchronous and asynchronous callbacks")
