# AGENTS.md - Nonogram Julia Solver

## Project Overview

Constraint propagation solver for nonograms (Picross/Paint by Numbers) using Julia with multi-threading. Single-file project with `nonogram_solver.jl` as the entry point.

**Note**: This is a CPU-based solver using constraint propagation + backtracking. The README previously mentioned GPU support but this is not implemented in the current codebase.

## Build Commands

### Install Dependencies
```bash
julia -e 'using Pkg; Pkg.instantiate()'
```

### Run Solver
```bash
julia nonogram_solver.jl [hints] [grid_size] [max_solutions] [mode]

# Examples:
julia nonogram_solver.jl                    # 9x9 with [1,1,1] hints
julia nonogram_solver.jl "1,1,1" 9 1000000  # 1M sample limit
julia nonogram_solver.jl "2,2" 5 1000       # 5x5 with [2,2] hints
julia nonogram_solver.jl "1,1,1" 9 0 entropy   # entropy mode (streaming, default)
julia nonogram_solver.jl "1,1,1" 9 0 enumerate # enumerate mode (stores all solutions)
```

### Arguments
| Arg | Description | Default |
|-----|-------------|---------|
| 1 | Hints as comma-separated integers (applied to all rows/cols) | "1,1,1" |
| 2 | Grid size (N×N) | 9 |
| 3 | Max solutions (0 = unlimited) | 0 |
| 4 | Mode: "entropy" or "enumerate" | "entropy" |

### Multi-threading
```bash
julia -t 16 nonogram_solver.jl "1,1,1" 9  # -t sets thread count
```

### Testing
No formal test suite exists. Test manually:
```bash
# Quick functional test
julia nonogram_solver.jl "1" 5 100

# Verify different hint patterns
julia nonogram_solver.jl "1,1,1" 9 1000
julia nonogram_solver.jl "2,2" 5 1000

# Performance benchmark
julia -t 16 nonogram_solver.jl "1,1,1" 10 100000
```

### Linting/Formatting
```bash
# Install JuliaFormatter
julia -e 'using Pkg; Pkg.add("JuliaFormatter")'

# Format code
julia -e 'using JuliaFormatter; format(".")'
```

## Code Style Guidelines

### General
- Julia uses snake_case for functions/variables, PascalCase for types/modules
- 2-space indentation
- Maximum ~600 lines per file
- Use sections with `# ==== Title ====` comments

### Imports
```julia
using Base.Threads        # stdlib only in main solver
# Import only what's needed, avoid wildcard where practical
```

### Types
- Use explicit type annotations on function signatures: `function foo(x::Int)::Vector{Int}`
- Use `Int8` for grid cells: `0=unknown, 1=filled, -1=empty`
- Use `Matrix{Int8}` for grids, `Vector{Vector{Int8}}` for config arrays
- Mutable state uses `mutable struct`, immutable uses `struct`
- Return types: use `::Symbol` for status flags (`:solved`, `:contradiction`, `:ongoing`)

### Naming Conventions
- Functions: `snake_case` (e.g., `propagate!`, `find_branch_cell`)
- Types: `PascalCase` (e.g., `SolverState`, `EntropyAccumulator`)
- Constants: `ALL_CAPS` if truly constant, otherwise `snake_case`
- Mutating functions: append `!` (e.g., `solve_from_state!`)

### Performance Patterns
- Use `@inbounds` for tight loops when safety is assured
- Use views (`@view` or `view()`) to avoid copying
- Preallocate buffers; avoid allocations in hot paths
- Use `@spawn` for thread-parallel work (lines 397-412)
- Use `fill!` instead of loops for initialization

### Error Handling
- Return status symbols (`:solved`, `:contradiction`, `:ongoing`) rather than throwing
- Use early returns: `n_alive == 0 && return :contradiction`
- Avoid exceptions in hot paths

### Structs
```julia
# Immutable (preferred)
struct SolverState
  grid::Matrix{Int8}
  row_alive::Vector{Vector{Bool}}
  col_alive::Vector{Vector{Bool}}
end

# Mutable (when needed)
mutable struct EntropyAccumulator
  fill_counts::Matrix{Int64}
  n_solutions::Int64
  first_solution::Union{Matrix{Int8},Nothing}
  last_solution::Union{Matrix{Int8},Nothing}
end
```

### Documentation
- Module-level docstrings with `"""..."""`
- Comment sections with `# ==== Section Name ====`
- Keep inline comments minimal; code should be self-explanatory

## File Structure
```
nonogram/
├── nonogram_solver.jl    # Main solver (~590 lines)
├── Project.toml          # Julia dependencies
└── README.md             # User documentation
```

## Key Algorithms

### Constraint Propagation (lines 83-187)
- `filter_line!`: Filters configs that are incompatible with current cell values
- `compute_forced!`: Finds cells that have the same value in all remaining configs
- `propagate!`: Iterates until no more forced cells are found

### Branch cell selection (lines 189-211)
- `find_branch_cell`: Selects cell with minimum combined row+col alive config count

### Backtracking modes
- **Entropy mode** (lines 263-292): Streaming probability accumulation, O(N²) memory
- **Enumerate mode** (lines 298-329): Stores all solutions in a vector

### Parallelization (lines 347-468)
- First-row config partitioning with round-robin thread assignment
- Thread-local accumulators merged after completion

## Current Limitations

- Uniform hints only (same hints for all rows and columns)
- CPU-only (no GPU acceleration in current code)
- No separate row/column hint support in CLI
