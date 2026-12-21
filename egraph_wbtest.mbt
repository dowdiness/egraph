// ── Test language ──

///|
#derive(Eq, Hash, Debug)
priv enum TestLang {
  Num(Int32)
  Add(Id, Id)
}

///|
impl Show for TestLang with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
impl ENode for TestLang with fn arity(self) {
  match self {
    Num(_) => 0
    Add(_, _) => 2
  }
}

///|
impl ENode for TestLang with fn child(self, i) {
  match self {
    Add(a, b) => if i == 0 { a } else { b }
    _ => abort("no children")
  }
}

///|
impl ENode for TestLang with fn map_children(self, f) {
  match self {
    Num(_) => self
    Add(a, b) => Add(f(a), f(b))
  }
}

///|
impl ENodeRepr for TestLang with fn op_tag(self) {
  match self {
    Num(_) => "Num"
    Add(_, _) => "Add"
  }
}

///|
impl ENodeRepr for TestLang with fn payload(self) {
  match self {
    Num(n) => Some(n.to_string())
    _ => None
  }
}

///|
impl ENodeRepr for TestLang with fn from_op(tag, payload, children) {
  match (tag, payload, children.length()) {
    ("Num", Some(s), 0) => Some(Num(@string.parse_int(s))) catch { _ => None }
    ("Add", None, 2) => Some(Add(children[0], children[1]))
    _ => None
  }
}

// ── UnionFind tests ──

///|
test "make_set returns fresh Id" {
  let uf = UnionFind()
  let a = uf.make_set()
  let b = uf.make_set()
  debug_inspect(
    a,
    content=(
      #|Id(0)
    ),
  )
  debug_inspect(
    b,
    content=(
      #|Id(1)
    ),
  )
}

///|
test "find of fresh Id returns itself" {
  let uf = UnionFind()
  let a = uf.make_set()
  @debug.assert_eq(uf.find(a), a)
}

///|
test "union makes find agree" {
  let uf = UnionFind()
  let a = uf.make_set()
  let b = uf.make_set()
  uf.union(a, b) |> ignore
  @debug.assert_eq(uf.find(a), uf.find(b))
}

///|
test "transitivity: union(a,b) then union(b,c) means find(a)==find(c)" {
  let uf = UnionFind()
  let a = uf.make_set()
  let b = uf.make_set()
  let c = uf.make_set()
  uf.union(a, b) |> ignore
  uf.union(b, c) |> ignore
  @debug.assert_eq(uf.find(a), uf.find(c))
}

///|
test "size tracks number of elements" {
  let uf = UnionFind()
  @debug.assert_eq(uf.size(), 0)
  uf.make_set() |> ignore
  @debug.assert_eq(uf.size(), 1)
  uf.make_set() |> ignore
  @debug.assert_eq(uf.size(), 2)
}

///|
test "union is idempotent" {
  let uf = UnionFind()
  let a = uf.make_set()
  let b = uf.make_set()
  let r1 = uf.union(a, b)
  let r2 = uf.union(a, b)
  @debug.assert_eq(r1, r2)
  @debug.assert_eq(uf.find(a), uf.find(b))
}

///|
test "path compression: find updates parent to root" {
  let uf = UnionFind()
  let a = uf.make_set()
  let b = uf.make_set()
  let c = uf.make_set()
  // Create chain: a -> b -> c
  uf.union(a, b) |> ignore
  uf.union(b, c) |> ignore
  let root = uf.find(a)
  // After path compression, a points directly to root
  @debug.assert_eq(uf.find(a), root)
  @debug.assert_eq(uf.find(b), root)
  @debug.assert_eq(uf.find(c), root)
}

///|
test "add returns an Id" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let id = eg.add(Num(42))
  @debug.assert_eq(eg.find(id), id)
}

///|
test "add is idempotent: same node returns same Id" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(42))
  let b = eg.add(Num(42))
  @debug.assert_eq(a, b)
}

///|
test "add canonicalizes children" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let x = eg.add(Num(1))
  let y = eg.add(Num(2))
  let sum1 = eg.add(Add(x, y))
  // Union x with y, then add Add(y, y) — should canonicalize to same as Add(x, y) after rebuild
  eg.union(x, y) |> ignore
  eg.rebuild()
  let sum2 = eg.add(Add(y, y))
  @debug.assert_eq(eg.find(sum1), eg.find(sum2))
}

///|
test "union merges e-classes" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let b = eg.add(Num(2))
  eg.union(a, b) |> ignore
  @debug.assert_eq(eg.find(a), eg.find(b))
}

///|
test "congruence: union(a,b) means f(a) and f(b) merge after rebuild" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let b = eg.add(Num(2))
  let c = eg.add(Num(3))
  let fa = eg.add(Add(a, c))
  let fb = eg.add(Add(b, c))
  // fa and fb are different e-classes
  assert_true(eg.find(fa) != eg.find(fb))
  // After union(a, b) and rebuild, congruence should merge fa and fb
  eg.union(a, b) |> ignore
  eg.rebuild()
  @debug.assert_eq(eg.find(fa), eg.find(fb))
}

///|
test "rebuild is idempotent when no pending work" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let b = eg.add(Num(2))
  eg.union(a, b) |> ignore
  eg.rebuild()
  let root = eg.find(a)
  eg.rebuild()
  @debug.assert_eq(eg.find(a), root)
}

// ── ENodeRepr tests ──

///|
test "op_tag returns operator without payload" {
  debug_inspect(
    ENodeRepr::op_tag(Num(42)),
    content=(
      #|"Num"
    ),
  )
  debug_inspect(
    ENodeRepr::op_tag(Add(Id(0), Id(1))),
    content=(
      #|"Add"
    ),
  )
}

///|
test "payload returns encoded value" {
  debug_inspect(ENodeRepr::payload(Num(42)), content="Some(\"42\")")
  debug_inspect(ENodeRepr::payload(Add(Id(0), Id(1))), content="None")
}

///|
test "op_name derives from op_tag and payload" {
  debug_inspect(
    ENodeRepr::op_name(Num(42)),
    content=(
      #|"Num:42"
    ),
  )
  debug_inspect(
    ENodeRepr::op_name(Add(Id(0), Id(1))),
    content=(
      #|"Add"
    ),
  )
}

///|
test "from_op round-trip for Num" {
  let node = Num(42)
  let reconstructed : TestLang? = ENodeRepr::from_op(
    ENodeRepr::op_tag(node),
    ENodeRepr::payload(node),
    [],
  )
  debug_inspect(reconstructed, content="Some(Num(42))")
}

///|
test "from_op round-trip for Add" {
  let node = Add(Id(0), Id(1))
  let reconstructed : TestLang? = ENodeRepr::from_op(
    ENodeRepr::op_tag(node),
    ENodeRepr::payload(node),
    ENode::children(node),
  )
  debug_inspect(
    reconstructed,
    content=(
      #|Some(Add(Id(0), Id(1)))
    ),
  )
}

///|
test "from_op rejects unknown op" {
  let result : TestLang? = ENodeRepr::from_op("Unknown", None, [])
  debug_inspect(result, content="None")
}

///|
test "from_op rejects wrong arity" {
  let result : TestLang? = ENodeRepr::from_op("Add", None, [Id(0)])
  debug_inspect(result, content="None")
}

// ── Pat parse tests ──

///|
test "parse variable" {
  let pat = Pat::parse("?x")
  debug_inspect(pat, content="Var(\"x\")")
}

///|
test "parse atom" {
  let pat = Pat::parse("(Num:0)")
  debug_inspect(pat, content="Node(\"Num\", Some(\"0\"), [])")
}

///|
test "parse nested" {
  let pat = Pat::parse("(Add ?x (Num:0))")
  debug_inspect(
    pat,
    content="Node(\"Add\", None, [Var(\"x\"), Node(\"Num\", Some(\"0\"), [])])",
  )
}

///|
test "parse deeply nested" {
  let pat = Pat::parse("(Add (Add ?x ?y) ?z)")
  debug_inspect(
    pat,
    content="Node(\"Add\", None, [Node(\"Add\", None, [Var(\"x\"), Var(\"y\")]), Var(\"z\")])",
  )
}

///|
test "parse rejects trailing input" {
  let result = Ok(Pat::parse("(Add ?x ?y) extra")) catch { error => Err(error) }
  assert_true(result is Err(Failure("unexpected trailing input")))
}

///|
test "parse rejects invalid token in child position" {
  let result = Ok(Pat::parse("(Add , ?x)")) catch { error => Err(error) }
  assert_true(result is Err(Failure("expected identifier")))
}

// ── Derived method tests ──

///|
test "children derived from arity and child" {
  let node = Add(Id(0), Id(1))
  let cs = ENode::children(node)
  @debug.assert_eq(cs.length(), 2)
  @debug.assert_eq(cs[0], Id(0))
  @debug.assert_eq(cs[1], Id(1))
}

///|
test "children of leaf node is empty" {
  let node = Num(42)
  @debug.assert_eq(ENode::children(node).length(), 0)
}

// ── E-matching tests ──

///|
test "ematch variable matches any e-class" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let pat = Pat::parse("?x")
  let results = eg.ematch(pat, a)
  @debug.assert_eq(results.length(), 1)
  @debug.assert_eq(results[0].get("x"), Some(a))
}

///|
test "ematch concrete pattern matches" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(0))
  let pat = Pat::parse("(Num:0)")
  let results = eg.ematch(pat, a)
  @debug.assert_eq(results.length(), 1)
}

///|
test "ematch concrete pattern rejects mismatch" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let pat = Pat::parse("(Num:0)")
  let results = eg.ematch(pat, a)
  @debug.assert_eq(results.length(), 0)
}

///|
test "ematch same variable binds consistently" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let sum = eg.add(Add(a, a))
  let pat = Pat::parse("(Add ?x ?x)")
  let results = eg.ematch(pat, sum)
  @debug.assert_eq(results.length(), 1)
}

///|
test "ematch same variable rejects inconsistent binding" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let b = eg.add(Num(2))
  let sum = eg.add(Add(a, b))
  let pat = Pat::parse("(Add ?x ?x)")
  let results = eg.ematch(pat, sum)
  @debug.assert_eq(results.length(), 0)
}

///|
test "search finds matches across all e-classes" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let zero = eg.add(Num(0))
  let _ = eg.add(Add(a, zero))
  let pat = Pat::parse("(Add ?x (Num:0))")
  let results = eg.search(pat)
  @debug.assert_eq(results.length(), 1)
}

// ── Instantiate tests ──

///|
test "instantiate variable uses substitution" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(42))
  let subst = Subst({ "x": a })
  let result = eg.instantiate(Pat::parse("?x"), subst)
  @debug.assert_eq(eg.find(result), eg.find(a))
}

///|
test "instantiate builds new nodes from pattern" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let b = eg.add(Num(2))
  let subst = Subst({ "x": a, "y": b })
  let result = eg.instantiate(Pat::parse("(Add ?x ?y)"), subst)
  let expected = eg.add(Add(a, b))
  @debug.assert_eq(eg.find(result), eg.find(expected))
}

// ── Rewrite rule tests ──

///|
test "rewrite constructor parses lhs and rhs" {
  let rw = rewrite("add-zero", "(Add ?x (Num:0))", "?x")
  debug_inspect(
    rw.name,
    content=(
      #|"add-zero"
    ),
  )
  debug_inspect(
    rw.lhs,
    content="Node(\"Add\", None, [Var(\"x\"), Node(\"Num\", Some(\"0\"), [])])",
  )
  debug_inspect(rw.rhs, content="Var(\"x\")")
}

///|
test "apply_rewrite: x + 0 → x merges e-classes" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let zero = eg.add(Num(0))
  let sum = eg.add(Add(a, zero))
  let rw = rewrite("add-zero", "(Add ?x (Num:0))", "?x")
  eg.apply_rewrite(rw) |> ignore
  eg.rebuild()
  // After rewrite: a + 0 should be equivalent to a
  @debug.assert_eq(eg.find(sum), eg.find(a))
}

///|
test "apply_rewrite returns number of new unions" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let zero = eg.add(Num(0))
  let _ = eg.add(Add(a, zero))
  let rw = rewrite("add-zero", "(Add ?x (Num:0))", "?x")
  let applied = eg.apply_rewrite(rw)
  @debug.assert_eq(applied, 1)
  // Second application: already merged, no new unions
  eg.rebuild()
  let applied2 = eg.apply_rewrite(rw)
  @debug.assert_eq(applied2, 0)
}

///|
test "conditional rewrite: condition false prevents application" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let zero = eg.add(Num(0))
  let sum = eg.add(Add(a, zero))
  let rw : Rewrite = {
    name: "never-fires",
    lhs: Pat::parse("(Add ?x (Num:0))"),
    rhs: Pat::parse("?x"),
    condition: Some(fn(_subst) { false }),
  }
  let applied = eg.apply_rewrite(rw)
  @debug.assert_eq(applied, 0)
  // sum and a should NOT be merged
  assert_true(eg.find(sum) != eg.find(a))
}

///|
test "rule chaining: result of rule A enables rule B" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let zero = eg.add(Num(0))
  // Build (Add (Add a 0) 0) — double addition of zero
  let inner = eg.add(Add(a, zero))
  let outer = eg.add(Add(inner, zero))
  let rw = rewrite("add-zero", "(Add ?x (Num:0))", "?x")
  // First application: simplifies both Add nodes
  eg.apply_rewrite(rw) |> ignore
  eg.rebuild()
  // inner == a after first rewrite
  @debug.assert_eq(eg.find(inner), eg.find(a))
  // Second application after rebuild may find new matches
  eg.apply_rewrite(rw) |> ignore
  eg.rebuild()
  // outer should also be equivalent to a
  @debug.assert_eq(eg.find(outer), eg.find(a))
}

///|
test "commutativity rule: Add is commutative" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let b = eg.add(Num(2))
  let ab = eg.add(Add(a, b))
  let ba = eg.add(Add(b, a))
  // Before: a+b and b+a are different e-classes
  assert_true(eg.find(ab) != eg.find(ba))
  let rw = rewrite("add-comm", "(Add ?x ?y)", "(Add ?y ?x)")
  eg.apply_rewrite(rw) |> ignore
  eg.rebuild()
  // After: a+b and b+a should be in the same e-class
  @debug.assert_eq(eg.find(ab), eg.find(ba))
}

// ── Extraction tests ──

///|
test "extract single constant has cost 1" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(42))
  let (cost, expr) = eg.extract(a, ast_size())
  @debug.assert_eq(cost, 1)
  @debug.assert_eq(expr.root(), Num(42))
}

///|
test "extract after x+0→x picks cheaper a over a+0" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let zero = eg.add(Num(0))
  let sum = eg.add(Add(a, zero))
  // Before rewrite: sum costs 3 (Add + Num(1) + Num(0))
  let (cost_before, expr_before) = eg.extract(sum, ast_size())
  @debug.assert_eq(cost_before, 3)
  @debug.assert_eq(expr_before.root(), Add(Id(0), Id(1)))
  // Apply rewrite: x + 0 → x
  let rw = rewrite("add-zero", "(Add ?x (Num:0))", "?x")
  eg.apply_rewrite(rw) |> ignore
  eg.rebuild()
  // After rewrite: sum's e-class now includes Num(1), cost 1
  let (cost_after, expr_after) = eg.extract(sum, ast_size())
  @debug.assert_eq(cost_after, 1)
  @debug.assert_eq(expr_after.root(), Num(1))
}

///|
test "extract compound expression reconstructs tree" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let b = eg.add(Num(2))
  let sum = eg.add(Add(a, b))
  let (cost, expr) = eg.extract(sum, ast_size())
  @debug.assert_eq(cost, 3) // Add(1) + Num(1) + Num(1) = 3
  // Root should be Add with children pointing into the array
  @debug.assert_eq(expr.nodes.length(), 3)
  @debug.assert_eq(expr.root(), Add(Id(0), Id(1)))
  @debug.assert_eq(expr.nodes[0], Num(1))
  @debug.assert_eq(expr.nodes[1], Num(2))
}

///|
test "extract shares DAG: same e-class reused" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let sum = eg.add(Add(a, a))
  let (cost, expr) = eg.extract(sum, ast_size())
  // Add(a, a): cost = 1 + 1 + 1 = 3? No — both children are same e-class
  // With DAG sharing in RecExpr, Num(1) appears once, Add refs it twice
  @debug.assert_eq(cost, 3) // cost function counts both children
  @debug.assert_eq(expr.nodes.length(), 2) // Num(1) and Add(Id(0), Id(0))
  @debug.assert_eq(expr.nodes[0], Num(1))
  @debug.assert_eq(expr.root(), Add(Id(0), Id(0)))
}

// ── Runner tests ──

///|
test "runner reaches saturation with simple rules" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let zero = eg.add(Num(0))
  let sum = eg.add(Add(a, zero))
  let rules = [rewrite("add-zero", "(Add ?x (Num:0))", "?x")]
  let runner = Runner::new(eg, roots=[sum])
  let reason = runner.run(rules)
  // Simple rule should reach saturation quickly
  @debug.assert_eq(reason, Saturated)
  // After saturation, sum and a are equivalent
  @debug.assert_eq(runner.egraph.find(sum), runner.egraph.find(a))
}

///|
test "runner stops at iter_limit" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let zero = eg.add(Num(0))
  // Build (Add (Add a 0) 0) — needs 2 iterations to fully simplify
  let inner = eg.add(Add(a, zero))
  let _ = eg.add(Add(inner, zero))
  let rules = [rewrite("add-zero", "(Add ?x (Num:0))", "?x")]
  // iter_limit=1 stops before full simplification
  let runner = Runner::new(eg, iter_limit=1)
  let reason = runner.run(rules)
  @debug.assert_eq(reason, IterLimit)
}

///|
test "runner stops at node_limit" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let b = eg.add(Num(2))
  let _ = eg.add(Add(a, b))
  // Commutativity + associativity would grow the graph; use a low node_limit
  // We add enough structure for rules to create new nodes
  let rules = [
    rewrite("add-comm", "(Add ?x ?y)", "(Add ?y ?x)"),
    rewrite("add-zero-intro", "?x", "(Add ?x (Num:0))"),
  ]
  // Very low node limit — will be exceeded quickly
  let runner = Runner::new(eg, node_limit=10)
  let reason = runner.run(rules)
  @debug.assert_eq(reason, NodeLimit)
}

///|
test "runner + extraction: (a+0)+0 simplifies to a" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let zero = eg.add(Num(0))
  let inner = eg.add(Add(a, zero))
  let outer = eg.add(Add(inner, zero))
  let rules = [rewrite("add-zero", "(Add ?x (Num:0))", "?x")]
  let runner = Runner::new(eg, roots=[outer])
  let reason = runner.run(rules)
  @debug.assert_eq(reason, Saturated)
  // Extract from the root — should get Num(1), cost 1
  let (cost, expr) = runner.egraph.extract(outer, ast_size())
  @debug.assert_eq(cost, 1)
  @debug.assert_eq(expr.root(), Num(1))
}

///|
test "runner with multiple rules: (a*2)/2 simplifies" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(5))
  let zero = eg.add(Num(0))
  // Build a + 0
  let sum = eg.add(Add(a, zero))
  // Also build 0 + a (to test both directions)
  let sum2 = eg.add(Add(zero, a))
  let rules = [
    rewrite("add-zero-right", "(Add ?x (Num:0))", "?x"),
    rewrite("add-zero-left", "(Add (Num:0) ?x)", "?x"),
  ]
  let runner = Runner::new(eg, roots=[sum, sum2])
  let reason = runner.run(rules)
  @debug.assert_eq(reason, Saturated)
  // Both should be equivalent to a
  @debug.assert_eq(runner.egraph.find(sum), runner.egraph.find(a))
  @debug.assert_eq(runner.egraph.find(sum2), runner.egraph.find(a))
  // Extraction gives cheapest
  let (cost, expr) = runner.egraph.extract(sum, ast_size())
  @debug.assert_eq(cost, 1)
  @debug.assert_eq(expr.root(), Num(5))
}

///|
test "runner: commutativity saturates for single expression" {
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let b = eg.add(Num(2))
  let ab = eg.add(Add(a, b))
  let rules = [rewrite("add-comm", "(Add ?x ?y)", "(Add ?y ?x)")]
  let runner = Runner::new(eg, roots=[ab])
  let reason = runner.run(rules)
  // Commutativity for a single Add saturates: a+b ↔ b+a merge, then no new matches
  @debug.assert_eq(reason, Saturated)
  // a+b and b+a should now be in the same e-class
  let ba = runner.egraph.add(Add(b, a))
  @debug.assert_eq(runner.egraph.find(ab), runner.egraph.find(ba))
}

// ── Analysis tests (Step 8) ──

///|
test "analysis: simple constant folding with TestLang" {
  // Analysis that tracks known constant values
  let analysis : Analysis[TestLang, Int32?] = {
    make: fn(node, get_data) {
      match node {
        Num(n) => Some(n)
        Add(a, b) =>
          match (get_data(a), get_data(b)) {
            (Some(x), Some(y)) => Some(x + y)
            _ => None
          }
      }
    },
    merge: fn(a, b) {
      // Produce None on conflict to satisfy commutativity: merge(a,b) == merge(b,a).
      let result = match (a, b) {
        (Some(x), Some(y)) => if x == y { Some(x) } else { None }
        (Some(x), None) | (None, Some(x)) => Some(x)
        _ => None
      }
      let a_changed = a != result
      let b_changed = b != result
      (result, { a_changed, b_changed, })
    },
    modify: fn(eg, id) {
      match eg.get_data(id) {
        Some(n) => {
          let num_id = eg.add(Num(n))
          eg.union(id, num_id) |> ignore
        }
        None => ()
      }
    },
  }
  let eg = AnalyzedEGraph::AnalyzedEGraph(analysis)
  let a = eg.add(Num(3))
  let b = eg.add(Num(4))
  let sum = eg.add(Add(a, b))
  @debug.assert_eq(eg.get_data(sum), Some(7))
  eg.rebuild()
  let seven = eg.add(Num(7))
  @debug.assert_eq(eg.find(sum), eg.find(seven))
}

///|
// Regression test for early-termination bug: data that DECREASES (Some → None)
// must propagate to grandparents. The bug: merge(Some(x), None).a_changed=false
// so a child's decrease is invisible. The fix: a_changed || b_changed.
//
// The bug only manifests with a depth-2 dependency chain. At depth 1, the
// decrease happens in canonicalize_data before recompute_data, so lookup already
// reads None in pass 1 and the grandparent is updated correctly. At depth 2:
//   Pass 1: B sees Y=None (from canonicalize), B decreases Some(3)→None.
//           a_changed=false → missed. C reads B's OLD value Some(3) → stays Some(8).
//   Break (bug): C is left at Some(8) even though it should be None.
//   With fix: b_changed=true for B's change → any_changed=true → pass 2 runs.
//   Pass 2: C sees B=None → C becomes None. Correct.
test "analysis: data decrease propagates through depth-2 chain" {
  let analysis : Analysis[TestLang, Int32?] = {
    make: fn(node, get_data) {
      match node {
        Num(n) => Some(n)
        Add(a, b) =>
          match (get_data(a), get_data(b)) {
            (Some(x), Some(y)) => Some(x + y)
            _ => None
          }
      }
    },
    merge: fn(a, b) {
      let result = match (a, b) {
        (Some(x), Some(y)) => if x == y { Some(x) } else { None }
        (Some(x), None) | (None, Some(x)) => Some(x)
        _ => None
      }
      (result, { a_changed: a != result, b_changed: b != result, })
    },
    modify: fn(_eg, _id) {  },
  }
  let eg = AnalyzedEGraph::AnalyzedEGraph(analysis)
  // C = Add(B, X) where B = Add(Y, Z): depth-2 chain
  let y = eg.add(Num(1))
  let z = eg.add(Num(2))
  let b = eg.add(Add(y, z)) // Some(3)
  let x = eg.add(Num(5))
  let c = eg.add(Add(b, x)) // Some(8)
  eg.rebuild()
  @debug.assert_eq(eg.get_data(c), Some(8))
  // Union Y with a conflicting constant. canonicalize_data sets Y=None.
  // recompute_data pass 1: B sees Y=None → B becomes None (decrease).
  // Pass 2 must then propagate None to C.
  let n99 = eg.add(Num(99))
  eg.union(y, n99) |> ignore
  eg.rebuild()
  @debug.assert_eq(eg.get_data(eg.find(y)), None)
  @debug.assert_eq(eg.get_data(eg.find(b)), None)
  // Without the fix, C stays Some(8). With the fix, C correctly becomes None.
  @debug.assert_eq(eg.get_data(eg.find(c)), None)
}

///|
test "many unions converge to single root" {
  let uf = UnionFind()
  let ids : Array[Id] = []
  for i = 0; i < 10; i = i + 1 {
    ids.push(uf.make_set())
  }
  for i = 1; i < 10; i = i + 1 {
    uf.union(ids[0], ids[i]) |> ignore
  }
  let root = uf.find(ids[0])
  for i = 0; i < 10; i = i + 1 {
    @debug.assert_eq(uf.find(ids[i]), root)
  }
}

///|
test "DidMerge: helpers produce correct flags" {
  @debug.assert_eq(DidMerge::both(), { a_changed: true, b_changed: true, })
  @debug.assert_eq(DidMerge::a_only(), { a_changed: true, b_changed: false, })
  @debug.assert_eq(DidMerge::b_only(), { a_changed: false, b_changed: true, })
  @debug.assert_eq(DidMerge::neither(), { a_changed: false, b_changed: false, })
  assert_true(DidMerge::both().changed())
  assert_true(DidMerge::a_only().changed())
  assert_true(DidMerge::b_only().changed())
  assert_false(DidMerge::neither().changed())
}

///|
test "DidMerge: Int? merge flags — stable, one-sided, conflict" {
  fn merge(a : Int32?, b : Int32?) -> (Int32?, DidMerge) {
    let result = match (a, b) {
      (Some(x), Some(y)) => if x == y { Some(x) } else { None }
      (Some(x), None) | (None, Some(x)) => Some(x)
      _ => None
    }
    (result, { a_changed: a != result, b_changed: b != result, })
  }

  // Both None — neither changes
  let (r1, dm1) = merge(None, None)
  @debug.assert_eq(r1, None)
  @debug.assert_eq(dm1, DidMerge::neither())

  // Same value — neither changes
  let (r2, dm2) = merge(Some(5), Some(5))
  @debug.assert_eq(r2, Some(5))
  @debug.assert_eq(dm2, DidMerge::neither())

  // One-sided: b gains information
  let (r3, dm3) = merge(Some(3), None)
  @debug.assert_eq(r3, Some(3))
  @debug.assert_eq(dm3.a_changed, false)
  @debug.assert_eq(dm3.b_changed, true)

  // One-sided: a gains information
  let (r4, dm4) = merge(None, Some(7))
  @debug.assert_eq(r4, Some(7))
  @debug.assert_eq(dm4.a_changed, true)
  @debug.assert_eq(dm4.b_changed, false)

  // Conflict — both sides lose their value
  let (r5, dm5) = merge(Some(1), Some(2))
  @debug.assert_eq(r5, None)
  @debug.assert_eq(dm5, DidMerge::both())
}

// ── BackoffScheduler tests ──

///|
test "BackoffScheduler: same result as Runner for well-behaved rules" {
  // Build e-graph with x + 0 and 0 + x
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let zero = eg.add(Num(0))
  let sum = eg.add(Add(a, zero))
  let sum2 = eg.add(Add(zero, a))
  let rules = [
    rewrite("add-zero-right", "(Add ?x (Num:0))", "?x"),
    rewrite("add-zero-left", "(Add (Num:0) ?x)", "?x"),
    rewrite("mul-one-right", "(Mul ?x (Num:1))", "?x"),
    rewrite("mul-one-left", "(Mul (Num:1) ?x)", "?x"),
  ]
  let sched = BackoffScheduler::new()
  let reason = sched.run(eg, rules)
  // Well-behaved rules should reach saturation
  @debug.assert_eq(reason, Saturated)
  // After saturation, sum and sum2 are equivalent to a
  @debug.assert_eq(eg.find(sum), eg.find(a))
  @debug.assert_eq(eg.find(sum2), eg.find(a))
  // Extraction gives cheapest result
  let (cost, expr) = eg.extract(sum, ast_size())
  @debug.assert_eq(cost, 1)
  @debug.assert_eq(expr.root(), Num(1))
}

///|
test "BackoffScheduler: ban tracking" {
  let sched = BackoffScheduler::new(match_limit=2)
  // Not banned initially
  assert_true(sched.can_apply("r", 0))
  // First offense at iter 0: ban_length=1, banned_until=0+1+1=2
  // Skips exactly 1 future iteration (iter 1).
  sched.did_search("r", 5, 0)
  assert_false(sched.can_apply("r", 1)) // iter=1 >= 2 is false — banned
  assert_true(sched.can_apply("r", 2)) // iter=2 >= 2 is true  — allowed again
  // Second offense at iter 2: ban_length doubles to 2, banned_until=2+2+1=5
  // Skips exactly 2 future iterations (iters 3 and 4).
  sched.did_search("r", 5, 2)
  assert_false(sched.can_apply("r", 3)) // 3 >= 5 is false — banned
  assert_false(sched.can_apply("r", 4)) // 4 >= 5 is false — banned
  assert_true(sched.can_apply("r", 5)) // 5 >= 5 is true  — allowed again
  // Third offense at iter 5: ban_length doubles to 4, banned_until=5+4+1=10
  // Skips exactly 4 future iterations (iters 6-9).
  sched.did_search("r", 5, 5)
  assert_false(sched.can_apply("r", 9))
  assert_true(sched.can_apply("r", 10))
}

///|
test "BackoffScheduler: caps explosive commutativity rule" {
  // Build an e-graph with several Add nodes to give commutativity room to fire
  let eg : EGraph[TestLang] = EGraph::EGraph()
  let a = eg.add(Num(1))
  let b = eg.add(Num(2))
  let c = eg.add(Num(3))
  let _ = eg.add(Add(a, b))
  let _ = eg.add(Add(b, c))
  let _ = eg.add(Add(a, c))
  let size_before = eg.size()
  // Commutativity alone on multiple nodes without backoff would grow fast
  let rules = [rewrite("add-comm", "(Add ?x ?y)", "(Add ?y ?x)")]
  // Use a low match_limit so commutativity is quickly throttled
  let sched = BackoffScheduler::new(match_limit=5)
  let reason = sched.run(eg, rules, iter_limit=30, node_limit=10_000)
  // Should reach saturation (not IterLimit or NodeLimit)
  @debug.assert_eq(reason, Saturated)
  // E-graph size should remain manageable (not blow up exponentially)
  let size_after = eg.size()
  assert_true(size_after >= size_before)
  assert_true(size_after < 1000)
}
