# Nonogram Constraint Propagation Solver

Exact solver for nonograms (Picross/Paint by Numbers) using Julia with multi-threading. Uses constraint propagation with backtracking to find all valid solutions.

## Requirements

```bash
# Install Julia
brew install julia  # macOS
# or download from https://julialang.org/
```

## Installation

```bash
# Install dependencies
julia -e 'using Pkg; Pkg.instantiate()'
```

## Usage

### Basic (9×9 with [1,1,1] hints)
```bash
julia nonogram_solver.jl
```

### Custom hints and grid size
```bash
# 5×5 with [2,2] hints
julia nonogram_solver.jl "2,2" 5

# 10×10 with [1,1,1] hints
julia nonogram_solver.jl "1,1,1" 10

# 7×7 with [3,1] hints
julia nonogram_solver.jl "3,1" 7
```

### Limit solutions
```bash
# Find at most 100 solutions
julia nonogram_solver.jl "1,1,1" 9 100

# Unlimited (default when 3rd arg is 0)
julia nonogram_solver.jl "1,1,1" 9 0
```

### Modes

- **entropy** (default): Streaming probability accumulation. Memory efficient (O(N²)), finds all solutions and shows probability map
- **enumerate**: Stores all solutions in memory. Use for small grids only

```bash
# Entropy mode (default)
julia nonogram_solver.jl "1,1,1" 9 0 entropy

# Enumerate mode
julia nonogram_solver.jl "1,1,1" 9 0 enumerate
```

### Multi-threading
```bash
# Use 16 threads
julia -t 16 nonogram_solver.jl "1,1,1" 10

# Use all available threads
julia -t auto nonogram_solver.jl "1,1,1" 10
```

## Arguments

| Arg | Description | Default |
|-----|-------------|---------|
| 1 | Hints as comma-separated integers (uniform for all rows/cols) | "1,1,1" |
| 2 | Grid size (N×N) | 9 |
| 3 | Max solutions (0 = unlimited) | 0 |
| 4 | Mode: "entropy" or "enumerate" | "entropy" |

## Algorithm

1. **Config Generation**: Generate all valid line configurations from hints
2. **Constraint Propagation**: Iteratively filter configs and deduce forced cells
3. **Branch & Backtrack**: When propagation can't continue, branch on uncertain cells
4. **Parallelization**: Partition first-row configs across threads, merge results

## Output

The solver outputs:
- Total solutions found
- Entropy/probability map (entropy mode only)
- First and last solutions found

## Limitations

- Uniform hints only (same hints for all rows and columns)
- CPU-only (no GPU support in current version)
- Memory scales with solution count in enumerate mode

## Files

- `nonogram_solver.jl` - Main solver (~590 lines)
- `Project.toml` - Julia dependencies
- `AGENTS.md` - Developer documentation
