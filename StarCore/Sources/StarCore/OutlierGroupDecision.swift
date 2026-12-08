import Foundation
import logging

/*
 This OutlierGroup extention contains all of the decision tree specific logic.

 Adding a new case to the Feature and giving a value for it in decisionTreeValue
 is all needed to add a new value to the decision tree criteria
 */

// XXX move these 

// different ways we split up data sets that are still overlapping
public enum DecisionSplitType: String, Sendable {
    case median
    case mean
    // XXX others ???
}

public let currentClassifier = Classifier()

public actor Classifier {
    private var classifiers: [TreeType: @Sendable () -> any OutlierGroupClassifier] = [:]
    
    public init() { }

    public func set(for treeType: TreeType,
                    classifier: @Sendable @escaping () -> any OutlierGroupClassifier)
    {
        classifiers[treeType] = classifier
    }

    public func get(for treeType: TreeType) -> (any OutlierGroupClassifier)? { classifiers[treeType]?() }
}


