#!/usr/bin/env julia
"""
Nonogram Solver: Constraint Propagation + Parallel Backtracking

Two modes:
  enumerate  — collect solution grids (careful with memory on large runs)
  entropy    — streaming probability map, O(N²) memory regardless of solution count

Usage:
    julia -t 16 nonogram_mt_solver_v4.jl "1,1,1" 9 100000 enumerate
    julia -t 16 nonogram_mt_solver_v4.jl "1,1,1" 10 0 entropy        # 0 = no limit
    julia -t 16 nonogram_mt_solver_v4.jl "1,1,1,1" 11 0 entropy
"""

using Base.Threads

# ============================================================================
# Configuration Generation
# ============================================================================

function generate_line_configs(grid_size::Int, hints::Vector{Int})::Vector{Vector{Int8}}
  isempty(hints) && return [zeros(Int8, grid_size)]
  sum(hints) + length(hints) - 1 > grid_size && return Vector{Int8}[]

  configs = Vector{Int8}[]
  n = length(hints)
  cur = zeros(Int8, grid_size)

  function place!(pos::Int, idx::Int)
    if idx > n
      push!(configs, copy(cur))
      return
    end
    run_len = hints[idx]
    remaining = sum(hints[idx:end]) + (n - idx + 1) - 1
    max_start = grid_size - remaining + 1
    for start in pos:max_start
      cur[start:start+run_len-1] .= Int8(1)
      place!(start + run_len + 1, idx + 1)
      cur[start:start+run_len-1] .= Int8(0)
    end
  end

  place!(1, 1)
  return configs
end

function pack_configs(configs::Vector{Vector{Int8}}, grid_size::Int)::Matrix{Int8}
  n = length(configs)
  mat = zeros(Int8, n, grid_size)
  @inbounds for i in 1:n, j in 1:grid_size
    mat[i, j] = configs[i][j]
  end
  return mat
end

# ============================================================================
# Solver State
# ============================================================================

struct SolverState
  grid::Matrix{Int8}                   # 0=unknown, 1=filled, -1=empty
  row_alive::Vector{Vector{Bool}}
  col_alive::Vector{Vector{Bool}}
end

function SolverState(grid_size::Int, n_row_configs::Vector{Int}, n_col_configs::Vector{Int})
  SolverState(
    zeros(Int8, grid_size, grid_size),
    [fill(true, n_row_configs[i]) for i in 1:grid_size],
    [fill(true, n_col_configs[j]) for j in 1:grid_size]
  )
end

function Base.copy(s::SolverState)
  SolverState(
    copy(s.grid),
    [copy(v) for v in s.row_alive],
    [copy(v) for v in s.col_alive]
  )
end

# ============================================================================
# Core Propagation
# ============================================================================

function filter_line!(alive::Vector{Bool}, config_mat::Matrix{Int8},
  line_vals::AbstractVector)::Int
  n_configs, n_cells = size(config_mat)
  n_alive = 0
  @inbounds for k in 1:n_configs
    alive[k] || continue
    ok = true
    for j in 1:n_cells
      v = line_vals[j]
      if v == Int8(1)
        if config_mat[k, j] != Int8(1)
          ok = false
          break
        end
      elseif v == Int8(-1)
        if config_mat[k, j] != Int8(0)
          ok = false
          break
        end
      end
    end
    if !ok
      alive[k] = false
    else
      n_alive += 1
    end
  end
  return n_alive
end

function compute_forced!(line_vals::AbstractVector, alive::Vector{Bool},
  config_mat::Matrix{Int8})::Int
  n_configs, n_cells = size(config_mat)
  n_alive = 0
  col_sums = zeros(Int, n_cells)

  @inbounds for k in 1:n_configs
    alive[k] || continue
    n_alive += 1
    for j in 1:n_cells
      col_sums[j] += config_mat[k, j]
    end
  end

  n_alive == 0 && return -1

  changes = 0
  @inbounds for j in 1:n_cells
    if line_vals[j] == Int8(0)
      if col_sums[j] == n_alive
        line_vals[j] = Int8(1)
        changes += 1
      elseif col_sums[j] == 0
        line_vals[j] = Int8(-1)
        changes += 1
      end
    end
  end
  return changes
end

function propagate!(state::SolverState,
  row_config_mats::Vector{Matrix{Int8}},
  col_config_mats::Vector{Matrix{Int8}};
  max_iter::Int=200)::Symbol
  N = size(state.grid, 1)

  for _ in 1:max_iter
    changed = false

    @inbounds for i in 1:N
      rv = view(state.grid, i, :)
      n_alive = filter_line!(state.row_alive[i], row_config_mats[i], rv)
      n_alive == 0 && return :contradiction
      c = compute_forced!(rv, state.row_alive[i], row_config_mats[i])
      c == -1 && return :contradiction
      c > 0 && (changed = true)
    end

    @inbounds for j in 1:N
      cv = view(state.grid, :, j)
      n_alive = filter_line!(state.col_alive[j], col_config_mats[j], cv)
      n_alive == 0 && return :contradiction
      c = compute_forced!(cv, state.col_alive[j], col_config_mats[j])
      c == -1 && return :contradiction
      c > 0 && (changed = true)
    end

    solved = true
    @inbounds for i in 1:N, j in 1:N
      if state.grid[i, j] == Int8(0)
        solved = false
        @goto not_solved
      end
    end
    @label not_solved
    solved && return :solved
    changed || return :ongoing
  end
  return :ongoing
end

# ============================================================================
# Branch cell selection
# ============================================================================

function find_branch_cell(state::SolverState)::Tuple{Int,Int}
  N = size(state.grid, 1)
  best_score = typemax(Int)
  best_i, best_j = 0, 0

  @inbounds for i in 1:N
    rac = sum(state.row_alive[i])
    for j in 1:N
      if state.grid[i, j] == Int8(0)
        score = rac + sum(state.col_alive[j])
        if score < best_score
          best_score = score
          best_i, best_j = i, j
        end
      end
    end
  end
  return (best_i, best_j)
end

# ============================================================================
# Streaming entropy accumulator — thread-local, zero allocation per solution
# ============================================================================

mutable struct EntropyAccumulator
  fill_counts::Matrix{Int64}
  n_solutions::Int64
  first_solution::Union{Matrix{Int8},Nothing}
  last_solution::Union{Matrix{Int8},Nothing}
end

EntropyAccumulator(N::Int) = EntropyAccumulator(
  zeros(Int64, N, N), 0, nothing, nothing
)

function record_solution!(acc::EntropyAccumulator, grid::Matrix{Int8})
  N = size(grid, 1)
  acc.n_solutions += 1
  @inbounds for i in 1:N, j in 1:N
    if grid[i, j] == Int8(1)
      acc.fill_counts[i, j] += 1
    end
  end
  if acc.first_solution === nothing
    acc.first_solution = copy(grid)
  end
  # Keep updating last — only the final copy persists
  acc.last_solution = copy(grid)
end

function merge_accumulators(accs::Vector{EntropyAccumulator})::EntropyAccumulator
  N = size(accs[1].fill_counts, 1)
  merged = EntropyAccumulator(N)
  for acc in accs
    merged.fill_counts .+= acc.fill_counts
    merged.n_solutions += acc.n_solutions
    if merged.first_solution === nothing && acc.first_solution !== nothing
      merged.first_solution = acc.first_solution
    end
    if acc.last_solution !== nothing
      merged.last_solution = acc.last_solution
    end
  end
  return merged
end

# ============================================================================
# Backtracking — entropy mode (streaming, no storage)
# ============================================================================

function solve_from_state_entropy!(acc::EntropyAccumulator,
  state::SolverState,
  row_config_mats::Vector{Matrix{Int8}},
  col_config_mats::Vector{Matrix{Int8}};
  max_solutions::Int=typemax(Int))
  stack = SolverState[state]

  while !isempty(stack) && acc.n_solutions < max_solutions
    current = pop!(stack)
    result = propagate!(current, row_config_mats, col_config_mats)

    if result == :solved
      record_solution!(acc, current.grid)
      continue
    elseif result == :contradiction
      continue
    end

    bi, bj = find_branch_cell(current)
    (bi == 0) && continue

    s_empty = copy(current)
    s_empty.grid[bi, bj] = Int8(-1)
    push!(stack, s_empty)

    s_fill = copy(current)
    s_fill.grid[bi, bj] = Int8(1)
    push!(stack, s_fill)
  end
end

# ============================================================================
# Backtracking — enumerate mode (stores solutions)
# ============================================================================

function solve_from_state(state::SolverState,
  row_config_mats::Vector{Matrix{Int8}},
  col_config_mats::Vector{Matrix{Int8}};
  max_solutions::Int=typemax(Int))::Vector{Matrix{Int8}}
  solutions = Matrix{Int8}[]
  stack = SolverState[state]

  while !isempty(stack) && length(solutions) < max_solutions
    current = pop!(stack)
    result = propagate!(current, row_config_mats, col_config_mats)

    if result == :solved
      push!(solutions, copy(current.grid))
      continue
    elseif result == :contradiction
      continue
    end

    bi, bj = find_branch_cell(current)
    (bi == 0) && continue

    s_empty = copy(current)
    s_empty.grid[bi, bj] = Int8(-1)
    push!(stack, s_empty)

    s_fill = copy(current)
    s_fill.grid[bi, bj] = Int8(1)
    push!(stack, s_fill)
  end

  return solutions
end

# ============================================================================
# Seeded state
# ============================================================================

function make_seeded_state(first_row_config::Vector{Int8},
  grid_size::Int,
  n_row_configs::Vector{Int},
  n_col_configs::Vector{Int},
  first_row_config_idx::Int)::SolverState
  state = SolverState(grid_size, n_row_configs, n_col_configs)
  state.grid[1, :] .= first_row_config
  fill!(state.row_alive[1], false)
  state.row_alive[1][first_row_config_idx] = true
  return state
end

# ============================================================================
# Parallel solver
# ============================================================================

function solve(row_hints::Vector{Vector{Int}}, col_hints::Vector{Vector{Int}};
  max_solutions::Int=0, mode::Symbol=:entropy, verbose::Bool=true)
  grid_size = length(row_hints)

  # Generate configs
  row_configs = [generate_line_configs(grid_size, h) for h in row_hints]
  col_configs = [generate_line_configs(grid_size, h) for h in col_hints]
  n_row_configs = length.(row_configs)
  n_col_configs = length.(col_configs)

  if verbose
    println("Row configs: $n_row_configs")
    println("Col configs: $n_col_configs")
    println("Naive search space: $(prod(Float64.(n_row_configs)))")
  end

  row_config_mats = [pack_configs(row_configs[i], grid_size) for i in 1:grid_size]
  col_config_mats = [pack_configs(col_configs[j], grid_size) for j in 1:grid_size]

  n_first = n_row_configs[1]
  nt = nthreads()

  if verbose
    println("First-row configs: $n_first, threads: $nt")
    println("Mode: $mode")
  end

  # Round-robin partition
  thread_assignments = [Int[] for _ in 1:nt]
  for (i, cfg_idx) in enumerate(1:n_first)
    push!(thread_assignments[mod1(i, nt)], cfg_idx)
  end

  if verbose
    counts = length.(thread_assignments)
    println("Configs per thread: min=$(minimum(counts)), max=$(maximum(counts))")
  end

  # Effective per-thread limit (0 = unlimited)
  per_thread_limit = max_solutions > 0 ? cld(max_solutions, nt) : typemax(Int)

  t_start = time()
  t_last_report = Ref(t_start)

  if mode == :entropy
    # ---- Streaming entropy mode ----
    tasks = map(1:nt) do t
      @spawn begin
        acc = EntropyAccumulator(grid_size)

        for cfg_idx in thread_assignments[t]
          acc.n_solutions >= per_thread_limit && break

          state = make_seeded_state(row_configs[1][cfg_idx], grid_size,
            n_row_configs, n_col_configs, cfg_idx)

          solve_from_state_entropy!(acc, state, row_config_mats, col_config_mats;
            max_solutions=per_thread_limit)
        end
        return acc
      end
    end

    # Merge
    accumulators = [fetch(t) for t in tasks]
    merged = merge_accumulators(accumulators)
    t_elapsed = time() - t_start

    if verbose
      println("\nSolutions found: $(merged.n_solutions)")
      println("Time: $(round(t_elapsed, digits=2))s")
      if t_elapsed > 0
        println("Rate: $(round(merged.n_solutions / t_elapsed, digits=0)) solutions/s")
      end
      mem_kb = grid_size * grid_size * 8 * nt ÷ 1024
      println("Memory (accumulators): ~$(mem_kb) KB for $nt threads")
    end

    return merged

  else
    # ---- Enumerate mode ----
    tasks = map(1:nt) do t
      @spawn begin
        local_solutions = Matrix{Int8}[]
        remaining = per_thread_limit

        for cfg_idx in thread_assignments[t]
          remaining <= 0 && break

          state = make_seeded_state(row_configs[1][cfg_idx], grid_size,
            n_row_configs, n_col_configs, cfg_idx)

          sols = solve_from_state(state, row_config_mats, col_config_mats;
            max_solutions=remaining)
          append!(local_solutions, sols)
          remaining -= length(sols)
        end
        return local_solutions
      end
    end

    all_solutions = Matrix{Int8}[]
    for task in tasks
      append!(all_solutions, fetch(task))
    end
    t_elapsed = time() - t_start

    if verbose
      println("\nSolutions found: $(length(all_solutions))")
      println("Time: $(round(t_elapsed, digits=2))s")
      if t_elapsed > 0
        println("Rate: $(round(length(all_solutions) / t_elapsed, digits=0)) solutions/s")
      end
    end

    return all_solutions
  end
end

# ============================================================================
# Display
# ============================================================================

function display_grid(grid::Matrix{Int8})
  N = size(grid, 1)
  for i in 1:N
    for j in 1:N
      c = grid[i, j]
      if c == Int8(1)
        print("█ ")
      elseif c == Int8(-1)
        print(". ")
      else
        print("? ")
      end
    end
    println()
  end
end

function display_entropy(merged::EntropyAccumulator)
  N = size(merged.fill_counts, 1)
  n = merged.n_solutions
  n == 0 && (println("No solutions found."); return)

  println("\nEntropy Map (probability each cell is filled):")
  for i in 1:N
    for j in 1:N
      p = merged.fill_counts[i, j] / n
      if p < 0.001
        printstyled("  . ", color=:red)
      elseif p > 0.999
        printstyled("  # ", color=:green)
      elseif p < 0.1
        printstyled(" $(lpad(round(p, digits=2), 4))", color=:yellow)
      elseif p > 0.9
        printstyled(" $(lpad(round(p, digits=2), 4))", color=:cyan)
      else
        print(" $(lpad(round(p, digits=2), 4))")
      end
    end
    println()
  end

  # Stats
  certain = sum((merged.fill_counts .== 0) .| (merged.fill_counts .== n))
  println("\nCertain cells (p=0 or p=1): $certain / $(N*N)")

  # Entropy per cell
  total_entropy = 0.0
  for i in 1:N, j in 1:N
    p = merged.fill_counts[i, j] / n
    if 0 < p < 1
      total_entropy += -p * log2(p) - (1 - p) * log2(1 - p)
    end
  end
  println("Total grid entropy: $(round(total_entropy, digits=2)) bits")
  println("Mean cell entropy: $(round(total_entropy / (N*N), digits=4)) bits")
end

# ============================================================================
# Main
# ============================================================================

function main()
  hint_str = length(ARGS) >= 1 ? ARGS[1] : "1,1,1"
  hints_vec = parse.(Int, split(hint_str, ','))
  grid_size = length(ARGS) >= 2 ? parse(Int, ARGS[2]) : 9
  max_sols = length(ARGS) >= 3 ? parse(Int, ARGS[3]) : 0
  mode_str = length(ARGS) >= 4 ? ARGS[4] : "entropy"
  mode = mode_str == "enumerate" ? :enumerate : :entropy

  row_hints = [hints_vec for _ in 1:grid_size]
  col_hints = [hints_vec for _ in 1:grid_size]

  println("="^60)
  println("Nonogram Constraint Propagation Solver v4")
  println("="^60)
  println("Grid: $(grid_size)×$(grid_size)")
  println("Hints: $hints_vec (uniform)")
  println("Max solutions: $(max_sols == 0 ? "unlimited" : max_sols)")
  println("Mode: $mode")
  println("Threads: $(nthreads())")
  println()

  result = solve(row_hints, col_hints; max_solutions=max_sols, mode=mode)

  println()
  println("="^60)
  println("RESULTS")
  println("="^60)

  if mode == :entropy
    merged = result::EntropyAccumulator
    println("Total solutions: $(merged.n_solutions)")

    display_entropy(merged)

    if merged.first_solution !== nothing
      println("\nFirst solution:")
      display_grid(merged.first_solution)
    end
    if merged.last_solution !== nothing
      println("\nLast solution:")
      display_grid(merged.last_solution)
    end
  else
    solutions = result::Vector{Matrix{Int8}}
    println("Solutions found: $(length(solutions))")
    if !isempty(solutions)
      println("\nFirst solution:")
      display_grid(solutions[1])
      if length(solutions) > 1
        println("\nLast solution:")
        display_grid(solutions[end])
      end
    end
  end
end

main()
