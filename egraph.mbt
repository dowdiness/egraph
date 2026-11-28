// ════════════════════════════════════════════════════════════════════
// E-Graph: Equality Graph Data Structure
// ════════════════════════════════════════════════════════════════════
//
// An e-graph compactly represents many equivalent programs simultaneously.
// It consists of:
//   - E-classes: sets of equivalent e-nodes (expressions that have been
//     proven equal by rewrite rules or explicit union).
//   - E-nodes: operators with children that point to e-classes (not
//     individual expressions), so one e-node implicitly represents all
//     combinations of its children's members.
//   - Union-Find: tracks which e-classes have been merged.
//   - Hashcons (memo): ensures structural sharing — identical e-nodes
//     always map to the same e-class.
//
// Key invariant: **congruence closure** — if two e-nodes have the same
// operator and their corresponding children belong to the same e-classes,
// then those e-nodes must also belong to the same e-class. The `rebuild`
// method restores this invariant after unions.
//
// References:
//   - egg paper: https://arxiv.org/abs/2004.03082
//   - "Fast and Extensible Equality Saturation" (Willsey et al., 2021)
// ════════════════════════════════════════════════════════════════════

///|
/// E-class identifier. Newtype wrapper around Int for type safety.
/// Each Id refers to a slot in the Union-Find's parent array.
#derive(Eq, Compare, Hash, Debug)
pub(all) struct Id(Int32)

///|
/// Domain-specific Show: display as just the integer for readability.
pub impl Show for Id with fn output(self, logger) {
  let Id(i) = self
  logger.write_string(i.to_string())
}

// ── Union-Find (Disjoint Set Forest) ──
//
// Tracks equivalence classes using a forest of trees.
// Each element points to a parent; the root of each tree is the
// canonical representative ("leader") of its equivalence class.
//
// Two optimizations give near-O(1) amortized operations:
//   1. **Path compression** (in `find`): after finding the root,
//      repoint every node on the path directly to the root.
//   2. **Union by rank** (in `union`): always attach the shorter
//      tree under the taller one, keeping trees shallow.

///|
/// Tree height upper bound for union by rank.
type Rank = Int32

///|
/// Union-Find with path compression and union by rank.
/// `parents[i]` is the parent of element i; roots point to themselves.
/// `ranks[i]` is an upper bound on the height of the subtree rooted at i.
#derive(Default, Debug)
priv struct UnionFind {
  parents : Array[Id]
  ranks : Array[Rank]
}

///|
fn UnionFind::UnionFind() -> UnionFind {
  Default::default()
}

///|
/// Create a new equivalence class. Returns a fresh Id.
fn UnionFind::make_set(self : UnionFind) -> Id {
  let id = Id(self.parents.length())
  self.parents.push(id)
  self.ranks.push(0)
  id
}

///|
/// Find the canonical representative with iterative path compression.
///
/// Two-pass algorithm:
///   Pass 1 — Chase parent pointers to find the root (the element
///            whose parent is itself).
///   Pass 2 — Walk the same path again, repointing every node
///            directly to the root ("path compression").
///
/// After compression, subsequent finds on the same elements are O(1).
/// Overall amortized cost: O(α(n)) ≈ O(1) per operation.
fn UnionFind::find(self : UnionFind, id : Id) -> Id {
  // Pass 1: walk to root
  let mut current = id
  while self.parents[current.0] != current {
    current = self.parents[current.0]
  }
  let root = current
  // Pass 2: compress path — flatten the tree
  current = id
  while current != root {
    let next = self.parents[current.0]
    self.parents[current.0] = root
    current = next
  }
  root
}

///|
/// Merge two equivalence classes by rank. Returns the new representative.
///
/// Union by rank keeps trees balanced:
///   - Attach the shorter tree under the taller one (rank unchanged).
///   - If both have equal rank, pick one as root and increment its rank.
///
/// This ensures tree height is at most O(log n), which combined with
/// path compression gives O(α(n)) amortized per operation.
fn UnionFind::union(self : UnionFind, a : Id, b : Id) -> Id {
  let root_a = self.find(a)
  let root_b = self.find(b)
  if root_a == root_b {
    return root_a
  }
  let Id(ra) = root_a
  let Id(rb) = root_b
  if self.ranks[ra] < self.ranks[rb] {
    self.parents[ra] = root_b // shorter tree (a) goes under taller tree (b)
    root_b
  } else if self.ranks[ra] > self.ranks[rb] {
    self.parents[rb] = root_a // shorter tree (b) goes under taller tree (a)
    root_a
  } else {
    self.parents[rb] = root_a // equal rank: b goes under a
    self.ranks[ra] = self.ranks[ra] + 1 // a's rank increases
    root_a
  }
}

///|
/// Current number of elements.
fn UnionFind::size(self : UnionFind) -> Int32 {
  self.parents.length()
}

// ── ENode trait ──
//
// Structural interface for e-node children.
//
// Design: uses indexed access (`arity` + `child`) instead of
// `children() -> Array[Id]` to avoid allocation in the e-matching
// hot loop, where we compare patterns against many nodes per e-class.
// The convenience method `children()` is provided as a default for
// non-hot-path code that wants a collected array.
//
// Implementors must provide: arity, child, map_children.
// Default derived: children.

///|
/// Structural access to children of an e-node.
/// Required: arity, child, map_children.
/// Default: children (derived from arity + child).
pub(open) trait ENode {
  fn arity(Self) -> Int32
  fn child(Self, Int32) -> Id
  fn map_children(Self, (Id) -> Id) -> Self
  fn children(Self) -> Array[Id] = _
}

///|
impl ENode with fn children(self) {
  let arr : Array[Id] = []
  for i = 0; i < self.arity(); i = i + 1 {
    arr.push(self.child(i))
  }
  arr
}

// ── ENodeRepr trait ──
//
// Serialization bridge between concrete e-node types (L) and the
// language-independent pattern type (Pat).
//
// Why not just use Eq?
//   `Eq` compares L == L (same type). But e-matching compares a Pat
//   (language-independent) against an L (language-specific) — different
//   types. ENodeRepr decomposes L into (tag, payload) so patterns can
//   match without knowing the concrete type.
//
// Design: `op_tag()` returns a string literal (zero allocation),
// `payload()` only allocates when a value exists. The tag/payload
// split happens at Pat parse time, not at match time, so the ematch
// hot loop does only cheap comparisons.
//
// Implementors must provide: op_tag, payload, from_op.
// Default derived: op_name.

///|
/// Serialization bridge for pattern matching.
/// Required: op_tag, payload, from_op.
/// Default: op_name (derived from op_tag + payload).
pub(open) trait ENodeRepr {
  fn op_tag(Self) -> String
  fn payload(Self) -> String?
  fn from_op(String, String?, Array[Id]) -> Self?
  fn op_name(Self) -> String = _
}

///|
impl ENodeRepr with fn op_name(self) {
  match self.payload() {
    Some(p) => "\{self.op_tag()}:\{p}"
    None => self.op_tag()
  }
}

// ── Pat (Pattern AST) ──
//
// Patterns are language-independent: they use string tags instead of
// concrete enum variants, so the same pattern engine works for any
// language that implements ENodeRepr.
//
// Example pattern: "(Add ?x (Num:0))"
//   → Node("Add", None, [Var("x"), Node("Num", Some("0"), [])])
//
// The tag/payload split (e.g. "Num:0" → tag="Num", payload=Some("0"))
// happens at parse time in Pat::parse, NOT at match time. This means
// the ematch hot loop only does cheap string equality checks.

///|
/// Pattern: either a variable or a concrete operator with child patterns.
/// Node stores (tag, payload?, children) — split at parse time, not match time.
#derive(Eq, Debug)
pub(all) enum Pat {
  Var(String)
  Node(String, String?, Array[Pat])
}

///|
pub impl Show for Pat with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// Match result: maps pattern variable names to e-class Ids.
///
/// Example: matching "(Add ?x ?y)" against Add(Id(0), Id(1))
///   → Subst({ "x": Id(0), "y": Id(1) })
#derive(Debug)
pub(all) struct Subst(Map[String, Id])

///|
/// Look up a pattern variable binding.
#alias("_[_]")
pub fn Subst::get(self : Subst, name : String) -> Id? {
  self.0.get(name)
}

// ── Pat parser ──

///|
/// Parse an s-expression string into a Pat.
/// Grammar:
///   pat  = var | '(' op pat* ')'
///   var  = '?' identifier
///   op   = tag (':' payload)?
pub fn Pat::parse(s : String) -> Pat raise Error {
  let chars = s.to_array()
  let (pat, next_pos) = parse_pat(chars, 0)
  let end_pos = skip_ws(chars, next_pos)
  if end_pos != chars.length() {
    raise Failure::Failure("unexpected trailing input")
  }
  pat
}

///|
fn parse_pat(chars : Array[Char], pos : Int32) -> (Pat, Int32) raise Error {
  let mut i = skip_ws(chars, pos)
  if i >= chars.length() {
    raise Failure::Failure("unexpected end of input")
  }
  if chars[i] == '?' {
    // Variable
    i = i + 1
    let start = i
    while i < chars.length() && is_ident_char(chars[i]) {
      i = i + 1
    }
    if i == start {
      raise Failure::Failure("expected variable name after '?'")
    }
    let name = String::from_array(chars[start:i].to_owned())
    (Var(name), i)
  } else if chars[i] == '(' {
    // Node: (op pat*)
    i = i + 1
    i = skip_ws(chars, i)
    // Read operator token (may contain ':')
    let op_start = i
    while i < chars.length() && is_ident_char(chars[i]) {
      i = i + 1
    }
    if i == op_start {
      raise Failure::Failure("expected operator name")
    }
    let op_token = String::from_array(chars[op_start:i].to_owned())
    let (tag, payload) = split_at_colon(op_token)
    // Read children
    let children : Array[Pat] = []
    i = skip_ws(chars, i)
    while i < chars.length() && chars[i] != ')' {
      let (child, next_i) = parse_pat(chars, i)
      children.push(child)
      i = skip_ws(chars, next_i)
    }
    if i >= chars.length() {
      raise Failure::Failure("expected ')'")
    }
    i = i + 1 // skip ')'
    (Node(tag, payload, children), i)
  } else {
    // Bare atom — treat as Node with no children
    let start = i
    while i < chars.length() && is_ident_char(chars[i]) {
      i = i + 1
    }
    if i == start {
      raise Failure::Failure("expected identifier")
    }
    let token = String::from_array(chars[start:i].to_owned())
    let (tag, payload) = split_at_colon(token)
    (Node(tag, payload, []), i)
  }
}

///|
/// Split "Tag:payload" on first ':'. Returns (tag, payload).
fn split_at_colon(s : String) -> (String, String?) {
  let chars = s.to_array()
  let mut colon_idx = -1
  for i = 0; i < chars.length(); i = i + 1 {
    if chars[i] == ':' {
      colon_idx = i
      break
    }
  }
  if colon_idx < 0 {
    (s, None)
  } else {
    let tag = String::from_array(chars[:colon_idx].to_owned())
    let payload = String::from_array(chars[colon_idx + 1:].to_owned())
    (tag, Some(payload))
  }
}

///|
fn skip_ws(chars : Array[Char], pos : Int32) -> Int32 {
  let mut i = pos
  while i < chars.length() && chars[i] == ' ' {
    i = i + 1
  }
  i
}

///|
fn is_ident_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_' ||
  c == ':' ||
  c == '-'
}

// ── EClass ──

///|
/// An equivalence class: a set of e-nodes that have been proven equivalent.
///
/// All nodes in the same e-class represent the same semantic value.
/// For example, after learning that `a * 2 == a << 1`, both e-nodes
/// would appear in the same e-class.
pub struct EClass[L] {
  nodes : Array[L]
}

// ── EGraph ──

///|
/// E-graph: manages e-nodes and e-classes with hashconsing.
///
/// Four core components:
///   - `uf`: Union-Find that tracks which e-class Ids are equivalent.
///   - `classes`: maps each canonical Id to its EClass (set of e-nodes).
///   - `memo`: hashcons table — maps each canonical e-node to its e-class Id.
///     Ensures structural sharing: adding the same e-node twice returns
///     the same Id. Also used to detect congruences during rebuild.
///   - `pending`: Ids that were recently merged and need congruence repair.
///     After union(a, b), rebuild must check if any e-nodes that pointed
///     to a or b should now be considered congruent.
pub struct EGraph[L] {
  priv uf : UnionFind
  classes : Map[Id, EClass[L]]
  priv memo : Map[L, Id]
  priv pending : Array[Id]
}

///|
#alias(new, deprecated="Use EGraph::EGraph() instead")
pub fn[L : Hash + Eq] EGraph::EGraph() -> EGraph[L] {
  { uf: UnionFind(), classes: Map([]), memo: Map([]), pending: [], }
}

///|
/// Find the canonical representative.
pub fn[L] EGraph::find(self : EGraph[L], id : Id) -> Id {
  self.uf.find(id)
}

///|
/// Whether there are pending congruences to process.
fn[L] EGraph::has_pending(self : EGraph[L]) -> Bool {
  self.pending.length() > 0
}

///|
/// Total number of e-class slots (Union-Find entries).
/// This grows monotonically — unions merge classes but don't remove slots.
pub fn[L] EGraph::size(self : EGraph[L]) -> Int32 {
  self.uf.size()
}

///|
/// Add an e-node to the e-graph. Returns its e-class Id.
///
/// Hashconsing: before inserting, canonicalize the node's children
/// (replace each child Id with its Union-Find root) and check the
/// memo table. If an identical canonical node already exists, return
/// its existing e-class Id — this is what makes the e-graph compact.
/// Otherwise, create a fresh e-class containing just this node.
pub fn[L : ENode + Hash + Eq] EGraph::add(self : EGraph[L], node : L) -> Id {
  // Step 1: Canonicalize children so Add(x, y) and Add(find(x), find(y))
  //         map to the same memo entry.
  let canonical = ENode::map_children(node, fn(child) { self.find(child) })
  // Step 2: Check hashcons — have we seen this exact canonical node before?
  match self.memo.get(canonical) {
    Some(id) => self.find(id)
    None => {
      let id = self.uf.make_set()
      self.classes[id] = { nodes: [canonical], }
      self.memo[canonical] = id
      id
    }
  }
}

///|
/// Merge two e-classes, asserting that a == b.
///
/// 1. Union the Ids in the Union-Find (determines winner/loser by rank).
/// 2. Move all e-nodes from the loser's e-class into the winner's.
/// 3. Remove the loser's e-class from the classes map.
/// 4. Push the merged Id onto `pending` so that `rebuild` will later
///    check for new congruences caused by this merge.
///
/// Note: this does NOT immediately restore the congruence invariant.
/// Call `rebuild()` after a batch of unions to restore it.
pub fn[L] EGraph::union(self : EGraph[L], a : Id, b : Id) -> Id {
  let root_a = self.find(a)
  let root_b = self.find(b)
  if root_a == root_b {
    return root_a
  }
  let merged = self.uf.union(root_a, root_b)
  let loser = if merged == root_a { root_b } else { root_a }
  // Merge e-class contents: move loser's nodes into winner
  match (self.classes.get(loser), self.classes.get(merged)) {
    (Some(loser_class), Some(winner_class)) =>
      winner_class.nodes.append(loser_class.nodes[:])
    _ => ()
  }
  self.classes.remove(loser)
  self.pending.push(merged) // schedule for congruence repair
  merged
}

///|
/// Restore the congruence invariant after a batch of unions.
///
/// Congruence closure: if f(a) and f(b) are in the e-graph and a == b
/// (same e-class), then f(a) and f(b) must also be in the same e-class.
/// Unions can violate this, so rebuild fixes it by:
///
///   1. Canonicalize all e-nodes (update children to Union-Find roots).
///   2. Deduplicate nodes within each e-class (same canonical form = same node).
///   3. Rebuild the memo (hashcons) table from scratch.
///   4. Detect congruences: if two e-classes contain the same canonical
///      e-node, they must be merged.
///   5. Apply discovered merges — which may create new congruences,
///      so repeat until no more pending work (fixed-point loop).
pub fn[L : ENode + Hash + Eq] EGraph::rebuild(self : EGraph[L]) -> Unit {
  while self.pending.length() > 0 {
    self.pending.clear()
    self.memo.clear()
    // Collect congruences to avoid mutating classes during iteration
    let to_union : Array[(Id, Id)] = []
    for id, eclass in self.classes {
      let canonical_id = self.find(id)
      // Canonicalize and deduplicate nodes in this e-class
      let new_nodes : Array[L] = []
      let seen : @hashset.HashSet[L] = @hashset.HashSet([])
      for node in eclass.nodes {
        let canonical = ENode::map_children(node, child => self.find(child))
        if seen.insert_and_check(canonical) {
          new_nodes.push(canonical)
        }
      }
      eclass.nodes.clear()
      eclass.nodes.append(new_nodes[:])
      // Rebuild memo and detect congruences
      for node in new_nodes {
        match self.memo.get(node) {
          // Another e-class already has this canonical node → congruence!
          Some(existing) =>
            if self.find(existing) != canonical_id {
              to_union.push((canonical_id, self.find(existing)))
            }
          // First time seeing this canonical node → register in memo
          None => self.memo[node] = canonical_id
        }
      }
    }
    // Apply discovered congruences (may trigger further pending work)
    for pair in to_union {
      self.union(pair.0, pair.1) |> ignore
    }
  }
}

// ── E-Matching ──
//
// E-matching finds all ways a pattern matches within an e-class.
// Unlike normal pattern matching (one expression → one result),
// e-matching searches across all equivalent expressions in an e-class,
// producing multiple substitutions.
//
// Algorithm (recursive, per e-class):
//   - Var("x"): matches anything — bind x to this e-class Id.
//   - Node(tag, payload, child_pats): for each e-node in the e-class
//     whose operator matches (tag, payload, arity), recursively match
//     each child pattern against the corresponding child e-class.
//     Combine results using substitution merging (ensuring consistency:
//     if ?x appears twice, both occurrences must bind to the same e-class).

///|
/// E-match a pattern against an e-class, returning all valid substitutions.
///
/// Returns one Subst per successful match. A pattern with N variables
/// produces substitutions mapping each variable to an e-class Id.
pub fn[L : ENode + ENodeRepr] EGraph::ematch(
  self : EGraph[L],
  pattern : Pat,
  eclass_id : Id,
) -> Array[Subst] {
  let canonical_id = self.find(eclass_id)
  match pattern {
    // A variable matches any e-class — just record the binding
    Var(name) => {
      let subst : Map[String, Id] = Map([])
      subst[name] = canonical_id
      [Subst(subst)]
    }
    // A concrete operator pattern must match some e-node in this e-class
    Node(tag, payload, child_pats) => {
      let results : Array[Subst] = []
      match self.classes.get(canonical_id) {
        None => ()
        Some(eclass) =>
          for node in eclass.nodes {
            // Check operator match: tag, payload, and arity must all agree
            if ENodeRepr::op_tag(node) == tag &&
              ENodeRepr::payload(node) == payload &&
              ENode::arity(node) == child_pats.length() {
              // Match children left-to-right, threading substitutions through.
              // Start with one empty substitution; each child may multiply
              // or filter the set of valid substitutions.
              let mut substs : Array[Subst] = [Subst(Map([]))]
              for i = 0; i < child_pats.length(); i = i + 1 {
                let child_id = self.find(ENode::child(node, i))
                let new_substs : Array[Subst] = []
                for s in substs {
                  // Recursively match child pattern against child e-class
                  let child_results = self.ematch(child_pats[i], child_id)
                  for s2 in child_results {
                    // Merge: ensures variable consistency (e.g., ?x == ?x)
                    match merge_substs(s, s2) {
                      Some(merged) => new_substs.push(merged)
                      None => () // conflict — discard this combination
                    }
                  }
                }
                substs = new_substs
              }
              results.append(substs[:])
            }
          }
      }
      results
    }
  }
}

///|
/// Merge two substitutions. Returns None if they disagree on a variable binding.
///
/// This enforces variable consistency: if pattern "(Add ?x ?x)" matches
/// a node Add(a, b), the substitution for the first ?x (binding a) must
/// agree with the substitution for the second ?x (binding b).
/// If a != b (different e-classes), merge returns None → match fails.
fn merge_substs(a : Subst, b : Subst) -> Subst? {
  let Subst(a_map) = a
  let Subst(b_map) = b
  let result = a_map.copy()
  for k, v in b_map {
    match result.get(k) {
      Some(existing) => if existing != v { return None } // conflict!
      None => result[k] = v
    }
  }
  Some(Subst(result))
}

///|
/// Search the entire e-graph for pattern matches across all e-classes.
///
/// Iterates over every canonical e-class and runs ematch against it.
/// Deduplicates by canonical Id to avoid matching the same e-class twice
/// (the classes map may contain stale keys that map to the same canonical Id).
pub fn[L : ENode + ENodeRepr] EGraph::search(
  self : EGraph[L],
  pattern : Pat,
) -> Array[(Id, Subst)] {
  let results : Array[(Id, Subst)] = []
  let visited : @hashset.HashSet[Id] = @hashset.HashSet([])
  for id, _ in self.classes {
    let canonical_id = self.find(id)
    if !visited.insert_and_check(canonical_id) {
      continue
    }
    let substs = self.ematch(pattern, canonical_id)
    for s in substs {
      results.push((canonical_id, s))
    }
  }
  results
}

///|
/// Instantiate a pattern with a substitution, adding new nodes to the e-graph.
///
/// This is the "apply" half of rewrite rules: after `search` finds matches,
/// `instantiate` builds the right-hand side of the rule using the matched
/// variable bindings.
///
/// Example: rule "(Add ?x (Num:0)) => ?x" (additive identity)
///   1. search finds: Subst({ "x": Id(3) }) for some Add(3, 0)
///   2. instantiate("?x", subst) returns Id(3) — the simplified result
///   3. union the original Add e-class with Id(3) to record the equivalence
pub fn[L : ENodeRepr + ENode + Hash + Eq] EGraph::instantiate(
  self : EGraph[L],
  pattern : Pat,
  subst : Subst,
) -> Id {
  let Subst(subst_map) = subst
  match pattern {
    // Variable: look up the binding in the substitution
    Var(name) =>
      match subst_map.get(name) {
        Some(id) => self.find(id)
        None => abort("unbound pattern variable: \{name}")
      }
    // Operator: recursively instantiate children, then add the node
    Node(tag, payload, child_pats) => {
      let child_ids : Array[Id] = []
      for child_pat in child_pats {
        child_ids.push(self.instantiate(child_pat, subst))
      }
      // Use from_op to construct the concrete language node from (tag, payload, children)
      match ENodeRepr::from_op(tag, payload, child_ids) {
        Some(node) => self.add(node)
        None => abort("from_op failed for tag: \{tag}")
      }
    }
  }
}

// ── Rewrite Rules ──
//
// A rewrite rule has a left-hand side (lhs) pattern to search for,
// and a right-hand side (rhs) pattern to instantiate. When applied:
//   1. Search the e-graph for all matches of lhs → get (e-class, Subst) pairs
//   2. For each match, instantiate rhs using the Subst → get a new e-class Id
//   3. Union the matched e-class with the new Id (asserting lhs == rhs)
//   4. Rebuild to restore congruence
//
// Optional `condition` allows conditional rewrites: the rule only fires
// when the condition function returns true for a given substitution.

///|
/// A rewrite rule: lhs pattern → rhs pattern.
pub struct Rewrite {
  priv name : String
  priv lhs : Pat
  priv rhs : Pat
  priv condition : ((Subst) -> Bool)?
}

///|
/// Convenience constructor: parse s-expression strings into a Rewrite.
pub fn rewrite(
  name : String,
  lhs : String,
  rhs : String,
) -> Rewrite raise Error {
  { name, lhs: Pat::parse(lhs), rhs: Pat::parse(rhs), condition: None, }
}

///|
/// Apply pre-collected matches for a rewrite rule.
///
/// For each match:
///   1. Check the optional condition (skip if it returns false).
///   2. Instantiate the rhs pattern using the matched substitution.
///   3. Union the matched e-class with the instantiated rhs e-class.
///
/// Returns the number of new unions performed.
/// Used by both `apply_rewrite` (single-rule convenience) and
/// `Runner::run` (batched two-phase equality saturation).
pub fn[L : ENode + ENodeRepr + Hash + Eq] EGraph::apply_matches(
  self : EGraph[L],
  rule : Rewrite,
  matches : Array[(Id, Subst)],
) -> Int32 {
  let mut applied = 0
  for pair in matches {
    let (matched_id, subst) = pair
    match rule.condition {
      Some(cond) => if !cond(subst) { continue }
      None => ()
    }
    let new_id = self.instantiate(rule.rhs, subst)
    if self.find(matched_id) != self.find(new_id) {
      self.union(matched_id, new_id) |> ignore
      applied = applied + 1
    }
  }
  applied
}

///|
/// Apply a rewrite rule to the e-graph (search + apply in one call).
///
/// Convenience wrapper: searches for lhs matches, then applies them.
/// Caller should call `rebuild()` afterward to restore congruence.
pub fn[L : ENode + ENodeRepr + Hash + Eq] EGraph::apply_rewrite(
  self : EGraph[L],
  rule : Rewrite,
) -> Int32 {
  let matches = self.search(rule.lhs)
  self.apply_matches(rule, matches)
}

// ── Extraction ──
//
// Extraction selects the lowest-cost equivalent expression from an e-class.
// Since each e-class may contain many equivalent e-nodes (and their children
// are e-classes too), extraction must choose the best e-node at each level.
//
// Algorithm (bottom-up fixed-point):
//   1. Iterate over all e-classes, computing the cost of each e-node using
//      the cost function and the best known child costs.
//   2. Track the cheapest node per canonical e-class.
//   3. Repeat until costs stabilize (fixed point). For acyclic e-graphs
//      this converges in one pass; cyclic ones (e.g., commutativity) may
//      need multiple passes.
//   4. Reconstruct the optimal expression tree by following best-node
//      choices from the root, producing a RecExpr (flattened array).

///|
/// A recursively-defined expression stored as a flat array.
/// nodes[i]'s children are Ids that index into this same array.
/// The root is always the last element.
pub struct RecExpr[L] {
  nodes : Array[L]
}

///|
/// Return the root node (last element).
pub fn[L] RecExpr::root(self : RecExpr[L]) -> L {
  self.nodes[self.nodes.length() - 1]
}

///|
/// Cost function type: given an e-node and a lookup for child costs,
/// return the node's cost. Using a function type (not a trait) because
/// the cost function doesn't vary by Self — it varies by use case.
pub struct CostFn[L]((L, (Id) -> Int32) -> Int32)

///|
/// Simplest cost function: AST size (1 per node + sum of children).
pub fn[L : ENode] ast_size() -> CostFn[L] {
  CostFn(fn(node, child_cost) {
    let mut cost = 1
    for i = 0; i < node.arity(); i = i + 1 {
      cost = cost + child_cost(node.child(i))
    }
    cost
  })
}

///|
/// Extract the lowest-cost expression from an e-class.
///
/// Returns (cost, RecExpr) where RecExpr is a flattened tree with the
/// root as the last element. Children in RecExpr nodes use Ids that
/// index into the RecExpr's nodes array.
pub fn[L : ENode] EGraph::extract(
  self : EGraph[L],
  root : Id,
  cost_fn : CostFn[L],
) -> (Int32, RecExpr[L]) {
  let best_cost : Map[Id, Int32] = Map([])
  let best_node : Map[Id, L] = Map([])
  let max_cost = 1_000_000_000
  let CostFn(f) = cost_fn
  // Child cost lookup: children of canonical nodes are already canonical,
  // so no extra find() needed inside the cost function.
  let child_cost = fn(child) {
    match best_cost.get(child) {
      Some(c) => c
      None => max_cost
    }
  }
  // Fixed-point iteration: compute minimum cost per e-class
  let mut changed = true
  while changed {
    changed = false
    for id, eclass in self.classes {
      let canonical_id = self.find(id)
      for node in eclass.nodes {
        // Canonicalize children for cost lookup
        let canonical = ENode::map_children(node, fn(child) { self.find(child) })
        let cost = f(canonical, child_cost)
        let current_best = match best_cost.get(canonical_id) {
          Some(c) => c
          None => max_cost
        }
        if cost < current_best {
          best_cost[canonical_id] = cost
          best_node[canonical_id] = canonical
          changed = true
        }
      }
    }
  }
  // Reconstruct the optimal expression tree into a RecExpr
  let canonical_root = self.find(root)
  let rec_nodes : Array[L] = []
  let id_to_idx : Map[Id, Id] = Map([])
  reconstruct(best_node, canonical_root, rec_nodes, id_to_idx, self) |> ignore
  let final_cost = match best_cost.get(canonical_root) {
    Some(c) => c
    None => max_cost
  }
  (final_cost, { nodes: rec_nodes, })
}

///|
/// Recursively reconstruct the optimal expression tree into a flat array.
/// Returns the index (as Id) in rec_nodes where this subtree was placed.
fn[L : ENode] reconstruct(
  best_node : Map[Id, L],
  eclass_id : Id,
  rec_nodes : Array[L],
  id_to_idx : Map[Id, Id],
  egraph : EGraph[L],
) -> Id {
  // Check if already reconstructed (handles DAG sharing)
  match id_to_idx.get(eclass_id) {
    Some(idx) => return idx
    None => ()
  }
  let node = match best_node.get(eclass_id) {
    Some(n) => n
    None => abort("no best node for e-class: \{eclass_id}")
  }
  // Recursively reconstruct children first, remapping Ids to array indices
  let remapped = node.map_children(fn(child) {
    reconstruct(best_node, egraph.find(child), rec_nodes, id_to_idx, egraph)
  })
  let idx = Id(rec_nodes.length())
  rec_nodes.push(remapped)
  id_to_idx[eclass_id] = idx
  idx
}

// ── Runner (Equality Saturation Loop) ──
//
// The Runner automates the equality saturation process: repeatedly
// search for pattern matches, apply rewrite rules, and rebuild the
// e-graph until no more changes occur (saturation) or a resource
// limit is hit.
//
// Each iteration follows the Read-Write-Rebuild pattern:
//   1. **Read phase**: search all rewrite rules, collecting matches.
//      Matches are collected BEFORE any writes so that all rules see
//      a consistent snapshot of the e-graph.
//   2. **Write phase**: instantiate the right-hand sides and union
//      them with their matched e-classes.
//   3. **Rebuild phase**: restore the congruence invariant, which may
//      expose new matches for the next iteration.
//
// Stopping conditions:
//   - Saturated: no rewrite rule produced a new union (fixed point).
//   - IterLimit: reached the maximum number of iterations.
//   - NodeLimit: the e-graph exceeded the maximum number of e-nodes.

///|
/// Why the equality saturation loop stopped.
#derive(Eq, Debug)
pub enum StopReason {
  Saturated
  IterLimit
  NodeLimit
}

///|
impl Show for StopReason with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
/// Equality saturation executor.
///
/// Wraps an e-graph and runs rewrite rules until saturation or a limit.
/// `roots` are Ids of interest (e.g., the expression to optimize) —
/// currently for bookkeeping, future use in extraction after saturation.
pub struct Runner[L] {
  priv egraph : EGraph[L]
  priv _roots : Array[Id]
  priv iter_limit : Int32
  priv node_limit : Int32
}

///|
/// Create a Runner with default limits.
/// iter_limit defaults to 30, node_limit defaults to 10_000.
pub fn[L] Runner::new(
  egraph : EGraph[L],
  roots~ : Array[Id] = [],
  iter_limit~ : Int32 = 30,
  node_limit~ : Int32 = 10_000,
) -> Runner[L] {
  { egraph, _roots: roots, iter_limit, node_limit, }
}

///|
/// Run equality saturation: apply rewrite rules until saturation or a limit.
///
/// Returns why the loop stopped.
pub fn[L : ENode + ENodeRepr + Hash + Eq] Runner::run(
  self : Runner[L],
  rules : Array[Rewrite],
) -> StopReason {
  for iter = 0; iter < self.iter_limit; iter = iter + 1 {
    // === Read Phase ===
    // Collect all matches before any writes, so every rule sees a
    // consistent e-graph snapshot (no cross-rule interference).
    let all_matches : Array[(Rewrite, Array[(Id, Subst)])] = []
    for rule in rules {
      let matches = self.egraph.search(rule.lhs)
      all_matches.push((rule, matches))
    }
    // === Write Phase ===
    // Apply rewrites at matched locations.
    let mut applied = 0
    for pair in all_matches {
      let (rule, matches) = pair
      applied = applied + self.egraph.apply_matches(rule, matches)
    }
    // === Rebuild Phase ===
    self.egraph.rebuild()
    // === Termination Check ===
    if applied == 0 {
      return Saturated
    }
    if self.egraph.size() > self.node_limit {
      return NodeLimit
    }
  }
  IterLimit
}

// ── BackoffScheduler (Exponential-Backoff Rule Scheduler) ──
//
// Extends the equality saturation loop with per-rule search budgets.
// Explosive rules (commutativity, associativity) can produce an exponential
// number of pattern matches each iteration, quickly bloating the e-graph.
//
// BackoffScheduler mitigates this by:
//   1. Counting search matches produced by each rule per iteration.
//   2. Banning any rule that exceeds `match_limit` search matches.
//   3. Doubling the ban length each time the same rule is banned again.
//
// Ban semantics: a rule banned at iteration `i` with `ban_length = k` is
// skipped for iterations i+1 through i+k (inclusive) — exactly `k` skipped
// iterations. `ban_length` starts at 1 and doubles on each repeat offense.
//
// This gives explosive rules exponentially less budget over time while
// leaving well-behaved rules completely unaffected.
//
// Known limitation: if all rules are currently banned, `applied == 0`
// returns `Saturated` even though some rules will become eligible later.
// This is the standard BackoffScheduler trade-off (egg uses the same
// approach): it conserves compute at the cost of potentially early exit.

///|
/// Per-rule state tracked by the scheduler.
priv struct RuleStats {
  mut ban_length : Int32 // Current ban duration; doubles each time rule is banned
  mut banned_until : Int32 // First iteration rule is allowed again; 0 = not banned
}

///|
/// Exponential-backoff rule scheduler.
///
/// Tracks per-rule search match counts. When a rule produces more than
/// `match_limit` matches in a single iteration, it is banned for `ban_length`
/// iterations and `ban_length` doubles. This prevents explosive rules
/// (commutativity, associativity) from dominating the saturation budget.
///
/// Default `match_limit` is 1000. Rule names must be unique across the
/// rules array passed to `run` — duplicate names share the same backoff bucket.
priv struct BackoffScheduler {
  match_limit : Int32
  stats : Map[String, RuleStats]
}

///|
fn BackoffScheduler::new(match_limit~ : Int32 = 1000) -> BackoffScheduler {
  { match_limit, stats: Map([]), }
}

///|
/// Returns false if the rule is currently banned for this iteration.
fn BackoffScheduler::can_apply(
  self : BackoffScheduler,
  name : String,
  iter : Int32,
) -> Bool {
  match self.stats.get(name) {
    Some(s) => iter >= s.banned_until
    None => true
  }
}

///|
/// Called after searching. Bans the rule if search_matches exceeded the limit.
/// A ban at iteration `i` with current `ban_length` skips iterations
/// i+1 through i+ban_length (i.e. exactly `ban_length` future iterations).
fn BackoffScheduler::did_search(
  self : BackoffScheduler,
  name : String,
  search_matches : Int32,
  iter : Int32,
) -> Unit {
  if search_matches > self.match_limit {
    let s = match self.stats.get(name) {
      Some(s) => s
      None => {
        let fresh = { ban_length: 1, banned_until: 0, }
        self.stats[name] = fresh
        fresh
      }
    }
    // banned_until = iter + ban_length + 1 so exactly ban_length future
    // iterations are skipped: can_apply returns false for iter+1..iter+ban_length.
    s.banned_until = iter + s.ban_length + 1
    s.ban_length = s.ban_length * 2
  }
}

///|
/// Run equality saturation with exponential-backoff scheduling.
///
/// Rules that produce more than `match_limit` search matches in one iteration
/// are banned for an exponentially growing number of subsequent iterations.
/// Returns `Saturated` when no rule applied (including when all rules are
/// temporarily banned — see module-level comment for the known limitation).
fn[L : ENode + ENodeRepr + Hash + Eq] BackoffScheduler::run(
  self : BackoffScheduler,
  egraph : EGraph[L],
  rules : Array[Rewrite],
  iter_limit~ : Int32 = 30,
  node_limit~ : Int32 = 10_000,
) -> StopReason {
  for iter = 0; iter < iter_limit; iter = iter + 1 {
    // === Read Phase ===
    // Collect matches only for non-banned rules; record search counts for backoff.
    let all_matches : Array[(Rewrite, Array[(Id, Subst)])] = []
    for rule in rules {
      if self.can_apply(rule.name, iter) {
        let matches = egraph.search(rule.lhs)
        self.did_search(rule.name, matches.length(), iter)
        all_matches.push((rule, matches))
      }
    }
    // === Write Phase ===
    let mut applied = 0
    for pair in all_matches {
      let (rule, matches) = pair
      applied = applied + egraph.apply_matches(rule, matches)
    }
    // === Rebuild Phase ===
    egraph.rebuild()
    // === Termination Check ===
    // NOTE: returns Saturated even if some rules were skipped due to backoff.
    if applied == 0 {
      return Saturated
    }
    if egraph.size() > node_limit {
      return NodeLimit
    }
  }
  IterLimit
}

// ── E-Class Analysis ──
//
// E-class analysis associates domain-specific data with each e-class.
// Classic example: constant folding — track known integer values per class.
//
// Design: uses a **function record** instead of a trait, sidestepping
// MoonBit's lack of associated types on traits. A trait would require
// `trait Analysis { type Data; ... }`, which MoonBit cannot express.
//
// The three callbacks form a lifecycle:
//   - `make`: compute initial data for a newly added e-node.
//   - `merge`: combine data when two e-classes are unioned.
//   - `modify`: optionally mutate the e-graph after merge (e.g., add
//     a constant-folded node to the class).
//
// `AnalyzedEGraph[L, D]` wraps `EGraph[L]` via composition, keeping
// analysis data in a side `Map[Id, D]`. This avoids modifying the
// core EGraph type (no `EGraph[L]` → `EGraph[L, D]` migration).

///|
/// Tracks whether merging changed either side of a union.
/// `a_changed`: the first argument was updated.
/// `b_changed`: the second argument was updated.
/// Returned by `Analysis.merge` to let callers skip redundant work on
/// e-classes whose analysis data is already stable.
#derive(Eq, Debug)
pub(all) struct DidMerge {
  a_changed : Bool
  b_changed : Bool
}

///|
pub impl Show for DidMerge with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub fn DidMerge::both() -> DidMerge {
  { a_changed: true, b_changed: true, }
}

///|
pub fn DidMerge::a_only() -> DidMerge {
  { a_changed: true, b_changed: false, }
}

///|
pub fn DidMerge::b_only() -> DidMerge {
  { a_changed: false, b_changed: true, }
}

///|
pub fn DidMerge::neither() -> DidMerge {
  { a_changed: false, b_changed: false, }
}

///|
/// True if either argument's analysis data changed.
/// Note: a union with unchanged data can still expose new structural work
/// (e.g. new nodes in the merged class), so this does not capture all e-graph changes.
pub fn DidMerge::changed(self : DidMerge) -> Bool {
  self.a_changed || self.b_changed
}

///|
/// Analysis callbacks: compute, merge, and react to per-e-class data.
pub(all) struct Analysis[L, D] {
  /// Compute data for a single e-node. `get_data` looks up children's data.
  make : (L, (Id) -> D) -> D
  /// Combine data from two e-classes being merged.
  /// Returns the merged datum and a `DidMerge` indicating which side changed.
  ///
  /// Required algebraic laws:
  ///   Commutative:  `merge(a, b).0 == merge(b, a).0`
  ///   Associative:  `merge(a, merge(b, c)).0 == merge(merge(a, b), c).0`
  ///   Idempotent:   `merge(a, a).0 == a`  (implied by the above + DidMerge semantics)
  /// Both commutativity and associativity are required because `rebuild` folds
  /// `merge` over arbitrarily many nodes in a class in unspecified order.
  ///
  /// `DidMerge` contract: `a_changed` must be true iff `merge(a,b).0 != a`,
  /// and `b_changed` iff `merge(a,b).0 != b`. This is used by `recompute_data`
  /// to detect convergence without requiring `D : Eq`. Violating this contract
  /// can cause early termination to produce stale analysis data.
  merge : (D, D) -> (D, DidMerge)
  /// Post-merge hook: may add nodes or union classes based on analysis data.
  modify : (AnalyzedEGraph[L, D], Id) -> Unit
}

///|
/// E-graph with per-e-class analysis data.
/// Wraps `EGraph[L]` and maintains a parallel `data` map.
pub struct AnalyzedEGraph[L, D] {
  egraph : EGraph[L]
  priv analysis : Analysis[L, D]
  // `data` is the live map; `scratch` is a pre-allocated buffer reused each
  // recompute_data pass. After each pass the two maps are swapped in O(1)
  // instead of allocating a fresh map and copying back N entries.
  priv mut data : Map[Id, D]
  priv mut scratch : Map[Id, D]
}

///|
#alias(new, deprecated="Use AnalyzedEGraph::AnalyzedEGraph(analysis) instead")
pub fn[L : Hash + Eq, D] AnalyzedEGraph::AnalyzedEGraph(
  analysis : Analysis[L, D],
) -> AnalyzedEGraph[L, D] {
  { egraph: EGraph::EGraph(), analysis, data: Map([]), scratch: Map([]), }
}

///|
/// Find the canonical representative.
pub fn[L, D] AnalyzedEGraph::find(self : AnalyzedEGraph[L, D], id : Id) -> Id {
  self.egraph.find(id)
}

///|
/// Look up analysis data for an e-class (using canonical Id).
pub fn[L, D] AnalyzedEGraph::get_data(
  self : AnalyzedEGraph[L, D],
  id : Id,
) -> D {
  let canonical = self.find(id)
  self.data[canonical]
}

///|
/// Add an e-node, compute its analysis data, and run the modify hook.
pub fn[L : ENode + Hash + Eq, D] AnalyzedEGraph::add(
  self : AnalyzedEGraph[L, D],
  node : L,
) -> Id {
  let id = self.egraph.add(node)
  // Only compute data if this e-class is new (no data yet)
  if self.data.get(id) is None {
    let d = (self.analysis.make)(node, fn(child) { self.get_data(child) })
    self.data[id] = d
    // Run modify hook — may add nodes or union based on new data
    (self.analysis.modify)(self, id)
  }
  id
}

///|
/// Merge two e-classes and merge their analysis data.
pub fn[L, D] AnalyzedEGraph::union(
  self : AnalyzedEGraph[L, D],
  a : Id,
  b : Id,
) -> Id {
  let root_a = self.find(a)
  let root_b = self.find(b)
  if root_a == root_b {
    return root_a
  }
  // Merge analysis data before union (both roots still valid)
  let data_a = self.data[root_a]
  let data_b = self.data[root_b]
  let (merged_data, _did_merge) = (self.analysis.merge)(data_a, data_b)
  // Perform the union in the underlying e-graph
  let winner = self.egraph.union(a, b)
  let loser = if winner == root_a { root_b } else { root_a }
  // Update data: winner gets merged data, loser is removed
  self.data[winner] = merged_data
  self.data.remove(loser)
  // Run modify hook — may react to the merge
  (self.analysis.modify)(self, winner)
  winner
}

///|
/// Rebuild the e-graph and re-merge analysis data for any congruences found.
pub fn[L : ENode + Hash + Eq, D] AnalyzedEGraph::rebuild(
  self : AnalyzedEGraph[L, D],
) -> Unit {
  // Keep rebuilding while analysis hooks are introducing new unions.
  while true {
    self.egraph.rebuild()
    self.canonicalize_data()
    let class_ids = self.canonical_class_ids()
    self.recompute_data(class_ids)
    for id in class_ids {
      (self.analysis.modify)(self, id)
    }
    if !self.egraph.has_pending() {
      break
    }
  }
}

///|
fn[L, D] AnalyzedEGraph::canonical_class_ids(
  self : AnalyzedEGraph[L, D],
) -> Array[Id] {
  let ids : Array[Id] = []
  let seen : @hashset.HashSet[Id] = @hashset.HashSet([])
  for id, _ in self.egraph.classes {
    let canonical = self.find(id)
    if seen.insert_and_check(canonical) {
      ids.push(canonical)
    }
  }
  ids
}

///|
fn[L, D] AnalyzedEGraph::canonicalize_data(self : AnalyzedEGraph[L, D]) -> Unit {
  let stale : Array[Id] = []
  for id, d in self.data {
    let canonical = self.find(id)
    if canonical != id {
      match self.data.get(canonical) {
        Some(existing) => {
          let (merged, _) = (self.analysis.merge)(existing, d)
          self.data[canonical] = merged
        }
        None => self.data[canonical] = d
      }
      stale.push(id)
    }
  }
  for id in stale {
    self.data.remove(id)
  }
}

///|
fn[L, D] AnalyzedEGraph::recompute_data(
  self : AnalyzedEGraph[L, D],
  class_ids : Array[Id],
) -> Unit {
  if class_ids.length() == 0 {
    return
  }
  // Bellman-Ford-style relaxation: propagate analysis data up through parent
  // e-classes. Each pass reads the previous pass's data (snapshot consistency),
  // so new information travels at most one dependency level per pass.
  // The loop bound of class_ids.length() guarantees termination for any
  // analysis — it is tight only for a linear chain; flat graphs converge in
  // 1 pass and early termination exits before the bound is reached.
  // Note: unlike classic Bellman-Ford (monotone decreasing), analysis data may
  // both increase and decrease; convergence relies on the pass bound and the
  // idempotence of merge, not on monotonicity.
  let pass_count = class_ids.length()
  // lookup reads self.data, which holds the previous pass's results.
  // This is intentional: it makes each pass a snapshot-consistent read,
  // matching Bellman-Ford's "previous distances" semantics.
  let lookup = fn(child) { self.get_data(child) }
  for pass = 0; pass < pass_count; pass = pass + 1 {
    // Write new data for every class into self.scratch (pre-allocated,
    // reused across passes). We never write to self.data mid-pass so all
    // classes see the same consistent view of the previous pass's data —
    // snapshot semantics matching Bellman-Ford's "previous distances".
    self.scratch.clear()
    for id in class_ids {
      match self.egraph.classes.get(id) {
        Some(eclass) => {
          // Fold make() over every e-node in the class, then join with merge().
          // An e-class is the join of all its members, so the analysis datum
          // is the join (least upper bound) of each node's datum.
          let mut combined : D? = None
          for node in eclass.nodes {
            let d = (self.analysis.make)(node, lookup)
            combined = match combined {
              Some(acc) => {
                let (merged, _) = (self.analysis.merge)(acc, d)
                Some(merged)
              }
              None => Some(d)
            }
          }
          match combined {
            Some(d) => self.scratch[id] = d
            // No nodes produced data; preserve the existing datum so we
            // don't lose information already accumulated for this class.
            None =>
              match self.data.get(id) {
                Some(old) => self.scratch[id] = old
                None => ()
              }
          }
        }
        // Class id is not in the current e-graph (stale slot); carry forward
        // whatever data we have rather than silently dropping it.
        None =>
          match self.data.get(id) {
            Some(old) => self.scratch[id] = old
            None => ()
          }
      }
    }
    // Early-termination check: did any class's datum change this pass?
    // We cannot use D : Eq, but merge gives an equivalent test:
    //   a_changed || b_changed  iff  old and new differ in the lattice.
    // a_changed alone would miss strict decreases: e.g. when two conflicting
    // constants merge, Some(5) becomes None. merge(Some(5), None) = Some(5)
    // with a_changed=false — the decrease is invisible to a_changed alone,
    // and a dependent parent would never be recomputed. Both flags false means
    // merge(old, new) == old == new: the data is unchanged.
    let mut any_changed = false
    for id, new_d in self.scratch {
      match self.data.get(id) {
        Some(old_d) => {
          let (_, did_merge) = (self.analysis.merge)(old_d, new_d)
          if did_merge.a_changed || did_merge.b_changed {
            any_changed = true
          }
        }
        // No previous datum: this is genuinely new information.
        None => any_changed = true
      }
    }
    // Reuse pre-allocated maps: swap pointers instead of allocating a fresh
    // map and copying N entries back. GC pressure stays flat across passes.
    let tmp = self.data
    self.data = self.scratch
    self.scratch = tmp
    if !any_changed {
      break
    }
  }
}

///|
/// Total number of e-class slots.
pub fn[L, D] AnalyzedEGraph::size(self : AnalyzedEGraph[L, D]) -> Int32 {
  self.egraph.size()
}

///|
/// Search for pattern matches (delegates to inner e-graph).
fn[L : ENode + ENodeRepr, D] AnalyzedEGraph::search(
  self : AnalyzedEGraph[L, D],
  pattern : Pat,
) -> Array[(Id, Subst)] {
  self.egraph.search(pattern)
}

///|
/// Instantiate a pattern using a substitution, routing through AnalyzedEGraph::add
/// so that analysis data is computed for all new nodes.
fn[L : ENodeRepr + ENode + Hash + Eq, D] AnalyzedEGraph::instantiate(
  self : AnalyzedEGraph[L, D],
  pattern : Pat,
  subst : Subst,
) -> Id {
  let Subst(subst_map) = subst
  match pattern {
    Var(name) =>
      match subst_map.get(name) {
        Some(id) => self.find(id)
        None => abort("unbound pattern variable: \{name}")
      }
    Node(tag, payload, child_pats) => {
      let child_ids : Array[Id] = []
      for child_pat in child_pats {
        child_ids.push(self.instantiate(child_pat, subst))
      }
      match ENodeRepr::from_op(tag, payload, child_ids) {
        Some(node) => self.add(node)
        None => abort("from_op failed for tag: \{tag}")
      }
    }
  }
}

///|
/// Apply matches for a rewrite rule, routing through AnalyzedEGraph's
/// own add/union so that analysis hooks fire for new nodes and merges.
fn[L : ENode + ENodeRepr + Hash + Eq, D] AnalyzedEGraph::apply_matches(
  self : AnalyzedEGraph[L, D],
  rule : Rewrite,
  matches : Array[(Id, Subst)],
) -> Int32 {
  let mut applied = 0
  for pair in matches {
    let (matched_id, subst) = pair
    match rule.condition {
      Some(cond) => if !cond(subst) { continue }
      None => ()
    }
    let new_id = self.instantiate(rule.rhs, subst)
    if self.find(matched_id) != self.find(new_id) {
      self.union(matched_id, new_id) |> ignore
      applied = applied + 1
    }
  }
  applied
}

///|
/// Extract the best expression (delegates to inner e-graph).
pub fn[L : ENode, D] AnalyzedEGraph::extract(
  self : AnalyzedEGraph[L, D],
  root : Id,
  cost_fn : CostFn[L],
) -> (Int32, RecExpr[L]) {
  self.egraph.extract(root, cost_fn)
}

///|
pub extend Id with Eq::{not_equal, equal}

///|
pub extend Id with Compare::{op_lt, op_le, op_ge, compare, op_gt}

///|
pub extend Id with Hash::{hash, hash_combine}

///|
pub extend Id with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Id with Show::{to_string, output}

///|
pub extend Pat with Eq::{not_equal, equal}

///|
pub extend Pat with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend Pat with Show::{to_string, output}

///|
pub extend Subst with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend StopReason with Eq::{not_equal, equal}

///|
pub extend StopReason with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend DidMerge with Eq::{not_equal, equal}

///|
pub extend DidMerge with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub extend DidMerge with Show::{to_string, output}
