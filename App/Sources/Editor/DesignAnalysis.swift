import PCBCore
import PCBLibrary
import PCBRules

extension EditorModel {
    /// The latest analysis. Computed in the background after each change;
    /// until it's ready the previous one is shown, so editing never waits on
    /// zone fills or design rule checks.
    var analysis: DesignAnalysis {
        let revision = document.revision
        if let latest = latestAnalysis, latest.revision == revision { return latest }
        if analysisRevisionInFlight != revision {
            analysisRevisionInFlight = revision
            let design = design
            // The pours the change didn't touch keep their fills.
            let previous = latestAnalysis ?? cachedAnalysis
            Task { [weak self] in
                let analysis = await Task.detached(priority: .userInitiated) {
                    DesignAnalysis(design: design, revision: revision, knowledge: PartLibrary.builtIn.knowledge, previous: previous)
                }.value
                guard let self, analysis.revision == self.document.revision else { return }
                self.latestAnalysis = analysis
            }
        }
        if let latest = latestAnalysis ?? cachedAnalysis { return latest }
        // The very first time there's nothing to show yet; compute it now.
        let analysis = DesignAnalysis(design: design, revision: revision, knowledge: PartLibrary.builtIn.knowledge)
        cachedAnalysis = analysis
        return analysis
    }

    /// The analysis of the design exactly as it is now, computed on the spot
    /// if the background one is behind. For exports and reports.
    var freshAnalysis: DesignAnalysis {
        let revision = document.revision
        if let latest = latestAnalysis, latest.revision == revision { return latest }
        if let cached = cachedAnalysis, cached.revision == revision { return cached }
        let analysis = DesignAnalysis(design: design, revision: revision, knowledge: PartLibrary.builtIn.knowledge)
        cachedAnalysis = analysis
        return analysis
    }
}
