using Sundials
using SafeTestsets
using Test

@testset "Generator" begin
    include("generator.jl")
end

@testset "CVODE" begin
    @safetestset "Roberts CVODE Simplified" begin
        include("cvode_Roberts_simplified.jl")
    end
    @safetestset "Roberts CVODE Direct" begin
        include("cvode_Roberts_dns.jl")
    end
    @safetestset "CVODES Direct" begin
        include("cvodes_dns.jl")
    end
    @safetestset "CVODES Adjoint" begin
        include("cvodes_adjoint.jl")
    end
end

@testset "IDA" begin
    @safetestset "Roberts IDA Simplified" begin
        include("ida_Roberts_simplified.jl")
    end
    @safetestset "Roberts IDA Direct" begin
        include("ida_Roberts_dns.jl")
    end
    @safetestset "Heat IDA Direct" begin
        include("ida_Heat2D.jl")
    end
    @safetestset "IDAS Forward" begin
        include("idas_forward.jl")
    end
    @safetestset "IDAS Adjoint" begin
        include("idas_adjoint.jl")
    end
    # Commented out because still uses the syntax from Grid which is a deprecated package
    #@testset "Cable IDA Direct" begin include("ida_Cable.jl") end
end

@testset "ARK" begin
    @safetestset "Roberts ARKStep Direct" begin
        include("arkstep_Roberts_dns.jl")
    end
    @safetestset "NonLinear ERKStep Direct" begin
        include("erkstep_nonlin.jl")
    end
    @safetestset "MRI two way couple" begin
        include("mri_twowaycouple.jl")
    end
    @safetestset "MRI ERKStep inner stepper" begin
        include("mri_erk_inner_stepper.jl")
    end
end

@testset "Kinsol" begin
    @safetestset "Kinsol Simplified" begin
        include("kinsol_mkin_simplified.jl")
    end
    @safetestset "Kinsol MKin" begin
        include("kinsol_mkinTest.jl")
    end
    @safetestset "Kinsol Banded" begin
        include("kinsol_banded.jl")
    end
    @safetestset "Kinsol NonlinearSolve" begin
        include("kinsol_nonlinear_solve.jl")
    end
    @safetestset "Simple interface GC rooting" begin
        include("simple_gc_rooting.jl")
    end
    @safetestset "Common interface GC rooting" begin
        include("kinsol_common_interface_gc_rooting.jl")
    end
end

@testset "Handle Tests" begin
    include("handle_tests.jl")
end

@testset "Common Interface" begin
    @safetestset "Algorithms" begin
        include("common_interface/algorithms.jl")
    end
    @safetestset "CVODE" begin
        include("common_interface/cvode.jl")
    end
    @safetestset "ARKODE" begin
        include("common_interface/arkode.jl")
    end
    @safetestset "IDA" begin
        include("common_interface/ida.jl")
    end
    @safetestset "Jacobians" begin
        include("common_interface/jacobians.jl")
    end
    @safetestset "FixedSizeArrays" begin
        include("common_interface/fixedsizearrays.jl")
    end
    # ContinuousCallback interp_points is Int on 32-bit; DiffEqBase range length
    # must be Int64 (OrdinaryDiffEq#4487) or Base._linspace raises InexactError.
    if Sys.WORD_SIZE == 64
        @safetestset "Callbacks" begin
            include("common_interface/callbacks.jl")
        end
    end
    @safetestset "Discrete state saves" begin
        include("common_interface/discrete_state_saves.jl")
    end
    @safetestset "Initial discrete parameter saves" begin
        include("common_interface/initial_discrete_saves.jl")
    end
    @safetestset "Iterator" begin
        include("common_interface/iterators.jl")
    end
    @safetestset "Errors" begin
        include("common_interface/errors.jl")
    end
    @safetestset "Mass Matrix" begin
        include("common_interface/mass_matrix.jl")
    end
    @safetestset "Preconditioners" begin
        include("common_interface/precs.jl")
    end
    @safetestset "Initialization" begin
        include("common_interface/initialization.jl")
    end
    @safetestset "Verbosity" begin
        include("common_interface/verbosity.jl")
    end
    @safetestset "Memory Leaks" begin
        include("common_interface/memory_leaks.jl")
    end
    @safetestset "Symbolic Interpolation" begin
        include("common_interface/symbolic_interpolation.jl")
    end
end

@testset "Interpolation" begin
    include("interpolation.jl")
end
