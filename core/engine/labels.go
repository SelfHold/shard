package engine

import (
	"encoding/json"
	"sort"
	"strings"
)

// Labels of logins (Connector API, "Labels"): an app puts labels on the
// logins it writes ("enclave.profile" = "a1b2c3d4") and names them in its
// own record LabelsKey, so Shard can show "Enclave profile: Work" instead of
// the bare value.

// LabelsKey is the app record that names an app's labels.
const LabelsKey = "shard.labels"

// labelsRecord is the JSON of a LabelsKey record:
//
//	{"labels": {"enclave.profile": {"name": "Enclave profile",
//	                                "values": {"a1b2c3d4": "Work"}}}}
type labelsRecord struct {
	Labels map[string]struct {
		Name   string            `json:"name"`
		Values map[string]string `json:"values"`
	} `json:"labels"`
}

// LabelKind is one label key with the names its app gave it.
type LabelKind struct {
	Key    string            // "<app id>.<name>"
	App    string            // the app that named it
	Name   string            // "Enclave profile"; "" = not named
	Values map[string]string // value → name
}

// LabelKinds returns every label an app named, by key. An app names only
// its own keys ("<app id>.…"); concurrent versions of a record are merged,
// and for one value the version listed last wins.
func (v appsView) LabelKinds() []LabelKind {
	var out []LabelKind
	for _, app := range v.idx.Apps() {
		item := v.item(v.idx.AppRecord(app, LabelsKey), true)
		kinds := map[string]*LabelKind{}
		for _, ver := range item.Versions {
			var rec labelsRecord
			if json.Unmarshal(ver.Data, &rec) != nil {
				continue
			}
			for key, l := range rec.Labels {
				if !strings.HasPrefix(key, app+".") || len(key) > 256 {
					continue
				}
				k := kinds[key]
				if k == nil {
					k = &LabelKind{Key: key, App: app, Values: map[string]string{}}
					kinds[key] = k
				}
				if name := strings.TrimSpace(l.Name); name != "" {
					k.Name = name
				}
				for value, name := range l.Values {
					if name = strings.TrimSpace(name); value != "" && name != "" {
						k.Values[value] = name
					}
				}
			}
		}
		for _, k := range kinds {
			out = append(out, *k)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Key < out[j].Key })
	return out
}

// LabelKinds: see appsView.LabelKinds.
func (e *Engine) LabelKinds() []LabelKind { return e.apps().LabelKinds() }
